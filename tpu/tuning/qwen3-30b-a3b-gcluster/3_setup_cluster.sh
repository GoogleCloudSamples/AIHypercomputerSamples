#!/bin/bash
#
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
_aihc_require_env "pt-cuj-003-qwen"

# gcluster job submit (v1.103.0+) checks Docker credential helpers locally before submitting jobs.
gcloud auth configure-docker gcr.io --quiet
gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet

echo "[$(date)] ==================== Preparing gcluster blueprint... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]
cp examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml .
# [END hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]

echo "[$(date)] ==================== Configuring blueprint... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]
python3 - gke-tpu-v6e-advanced.yaml <<'PY'
import os, pathlib, sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace("- storage.objectViewer", "- storage.admin")
text = text.replace(
    'system_node_pool_machine_type: "n2-standard-8"',
    'system_node_pool_machine_type: "e2-standard-8"',
)
if "system_node_pool_zones:" not in text:
    needle = '      system_node_pool_machine_type: "e2-standard-8"\n'
    if needle not in text:
        raise SystemExit("Error: expected system_node_pool_machine_type line not found in blueprint")
    text = text.replace(needle, needle + "      system_node_pool_zones: [$(vars.zone)]\n", 1)

for expected in (
    "- storage.admin",
    'system_node_pool_machine_type: "e2-standard-8"',
    "system_node_pool_zones: [$(vars.zone)]",
):
    if expected not in text:
        raise SystemExit(f"Error: blueprint update verification failed; missing {expected}")

tmp = path.with_suffix(".yaml.tmp")
tmp.write_text(text)
os.replace(tmp, path)
PY
# [END hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]

echo "[$(date)] ==================== Deploying cluster with gcluster... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "pt-cuj-003-qwen"; then
  # For non-demo environments, restrict API server access to your IP:
  # export AUTHORIZED_CIDR="$(curl -fsSL https://ifconfig.me)/32"
  AUTHORIZED_CIDR="${AUTHORIZED_CIDR:-0.0.0.0/0}"
  ./gcluster deploy gke-tpu-v6e-advanced.yaml \
    --vars project_id="${PROJECT:?}" \
    --vars deployment_name="${CLUSTER_NAME:?}" \
    --vars region="${REGION:?}" \
    --vars zone="${ZONE:?}" \
    --vars num_slices="${CLUSTER_NODEPOOL_COUNT:?}" \
    --vars tpu_topology="${TOPOLOGY:?}" \
    --vars authorized_cidr="${AUTHORIZED_CIDR}" \
    --vars reservation="${RESERVATION:-}" \
    --download-dependencies \
    -l IGNORE --auto-approve -w
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]

echo "[$(date)] ==================== Waiting for cluster operations and controllers... ===================="
OPS_DEADLINE=$((SECONDS + 1800))
while true; do
  OPS=$(gcloud container operations list \
    --project="${PROJECT:?}" \
    --filter="status=RUNNING AND targetLink ~ ${CLUSTER_NAME:?}" \
    --format="value(name)")
  if [ -z "${OPS}" ]; then
    break
  fi
  if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
    echo "ERROR: Timed out after 1800s waiting for cluster operations: ${OPS}" >&2
    exit 1
  fi
  echo "Cluster operations still running: ${OPS}. Waiting 15s..."
  sleep 15
done

# [START hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "pt-cuj-003-qwen"; then
  case "${HF_TOKEN:-}" in
    ""|YOUR_*|*[[:space:]]*)
      printf 'Error: HF_TOKEN is unset, contains whitespace, or uses an unreplaced placeholder. Export HF_TOKEN in this terminal first.\n' >&2
      false
      ;;
    *)
      # Fetch GKE cluster credentials for kubectl
      gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT:?}"

      # Configure gcluster job defaults
      ./gcluster job config set project "${PROJECT:?}"
      ./gcluster job config set cluster "${CLUSTER_NAME:?}"
      ./gcluster job config set location "${REGION:?}"

      # Store Hugging Face token in a Kubernetes Secret (avoiding plaintext tokens in PodSpecs)
      kubectl create secret generic hf-secret \
        --from-literal=hf_api_token="${HF_TOKEN:?}" \
        --dry-run=client -o yaml | \
        kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -

      # Extract gcluster GKE templates and configure HF_TOKEN secretKeyRef + 190Gi coordinator memory limit
      ./gcluster job gke-template-extract --output-dir=./gke-templates --overwrite
      python3 - ./gke-templates <<'PY'
import os, pathlib, sys

tdir = pathlib.Path(sys.argv[1])

js_path = tdir / "jobset.tmpl"
js = js_path.read_text()
secret_env_js = (
    "                - name: HF_TOKEN\n"
    "                  valueFrom:\n"
    "                    secretKeyRef:\n"
    "                      name: hf-secret\n"
    "                      key: hf_api_token\n"
)
if "name: hf-secret" not in js:
    old_block = (
        "                {" "{- if or $.Env (and $.Verbose (or $.IsTPU $.IsGPU)) }}\n"
        "                env:\n"
    )
    old_tail = (
        "                {" "{- end }}\n"
        "                {" "{- end }}\n"
        "                {" "{- end }}\n"
        "{" "{- if $.VolumeMountsYAML }}"
    )
    if old_block not in js or old_tail not in js:
        raise SystemExit("Error: expected env block not found in gke-templates/jobset.tmpl")
    js = js.replace(old_block, "                env:\n" + secret_env_js, 1)
    js = js.replace(
        old_tail,
        "                {" "{- end }}\n                {" "{- end }}\n{" "{- if $.VolumeMountsYAML }}",
        1,
    )
    tmp = js_path.with_suffix(".tmpl.tmp")
    tmp.write_text(js)
    os.replace(tmp, js_path)

pw_path = tdir / "pathways_jobset.tmpl"
pw = pw_path.read_text()
secret_env_pw = (
    "              - name: HF_TOKEN\n"
    "                valueFrom:\n"
    "                  secretKeyRef:\n"
    "                    name: hf-secret\n"
    "                    key: hf_api_token\n"
)
if "name: hf-secret" not in pw:
    wc_idx = pw.find("- name: workload-container")
    if wc_idx == -1:
        raise SystemExit("Error: workload-container not found in gke-templates/pathways_jobset.tmpl")
    anchor = "              - name: PATHWAYS_HEAD\n"
    env_idx = pw.find(anchor, wc_idx)
    if env_idx == -1:
        raise SystemExit("Error: PATHWAYS_HEAD env not found in workload-container")
    pw = pw[:env_idx] + secret_env_pw + pw[env_idx:]

old_mem = (
    "            - name: workload-container\n"
    "              image: {" "{.FullImageName}}\n"
    "              imagePullPolicy: Always\n"
    "              securityContext:\n"
    "                privileged: true\n"
    "              resources:\n"
    "                limits:\n"
    "                  cpu: \"24\"\n"
    "                  memory: \"100Gi\"\n"
)
new_mem = old_mem.replace('memory: "100Gi"', 'memory: "190Gi"')
if new_mem not in pw:
    if old_mem not in pw:
        raise SystemExit("Error: workload-container resources block not found in pathways_jobset.tmpl")
    pw = pw.replace(old_mem, new_mem, 1)

tmp = pw_path.with_suffix(".tmpl.tmp")
tmp.write_text(pw)
os.replace(tmp, pw_path)
PY
      ;;
  esac
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]

echo "Waiting for JobSet and Kueue controllers to be ready..."
kubectl -n jobset-system rollout status deployment/jobset-controller-manager --timeout=300s
kubectl -n kueue-system rollout status deployment/kueue-controller-manager --timeout=300s

echo "[$(date)] ==================== Cluster deployment completed. ===================="
