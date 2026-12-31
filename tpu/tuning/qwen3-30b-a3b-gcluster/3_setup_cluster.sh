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

echo "[$(date)] ==================== Preparing gcluster blueprint... ===================="
echo "[$(date)] ==================== Configuring blueprint... ===================="
gcloud auth configure-docker gcr.io --quiet
gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet

cp examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml .
python3 - gke-tpu-v6e-advanced.yaml <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
t = p.read_text().replace("- storage.objectViewer", "- storage.admin").replace(
    'system_node_pool_machine_type: "n2-standard-8"',
    'system_node_pool_machine_type: "e2-standard-8"',
)
if "system_node_pool_zones:" not in t:
    needle = '      system_node_pool_machine_type: "e2-standard-8"\n'
    if needle not in t:
        raise SystemExit("Error: system_node_pool_machine_type line not found")
    t = t.replace(needle, needle + "      system_node_pool_zones: [$(vars.zone)]\n", 1)
p.write_text(t)
PY

echo "[$(date)] ==================== Deploying cluster with gcluster... ===================="
AUTHORIZED_CIDR="${AUTHORIZED_CIDR:-0.0.0.0/0}"
./gcluster deploy gke-tpu-v6e-advanced.yaml \
    --vars "project_id=${PROJECT:?},deployment_name=${CLUSTER_NAME:?},region=${REGION:?},zone=${ZONE:?},num_slices=${CLUSTER_NODEPOOL_COUNT:?},tpu_topology=${TOPOLOGY:?},authorized_cidr=${AUTHORIZED_CIDR},reservation=${RESERVATION:-}" \
    --download-dependencies \
    -l IGNORE --auto-approve -w

# Fetch GKE cluster credentials for kubectl
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT:?}"

# Configure gcluster Defaults
./gcluster job config set project "${PROJECT:?}"
./gcluster job config set cluster "${CLUSTER_NAME:?}"
./gcluster job config set location "${REGION:?}"

# Store Hugging Face token in a Kubernetes Secret and patch gcluster templates
kubectl create secret generic hf-secret \
  --from-literal=hf_api_token="${HF_TOKEN:?}" \
  --dry-run=client -o yaml | \
  kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -
./gcluster job gke-template-extract --output-dir=./gke-templates --overwrite
python3 - ./gke-templates <<'PY'
import pathlib, sys
tdir = pathlib.Path(sys.argv[1])
def secret_env(pad):
    return "".join(pad + ln + "\n" for ln in (
        "- name: HF_TOKEN", "  valueFrom:", "    secretKeyRef:", "      name: hf-secret", "      key: hf_api_token"
    ))
js_p = tdir / "jobset.tmpl"
js = js_p.read_text()
if "name: hf-secret" not in js:
    ob = "                {" "{- if or $.Env (and $.Verbose (or $.IsTPU $.IsGPU)) }}\n                env:\n"
    ot = "                {" "{- end }}\n                {" "{- end }}\n                {" "{- end }}\n{" "{- if $.VolumeMountsYAML }}"
    if ob not in js or ot not in js:
        raise SystemExit("Error: expected env block not found in jobset.tmpl")
    js = js.replace(ob, "                env:\n" + secret_env("                "), 1).replace(
        ot, "                {" "{- end }}\n                {" "{- end }}\n{" "{- if $.VolumeMountsYAML }}", 1
    )
    js_p.write_text(js)
pw_p = tdir / "pathways_jobset.tmpl"
pw = pw_p.read_text()
if "name: hf-secret" not in pw:
    wc = pw.find("- name: workload-container")
    idx = pw.find("              - name: PATHWAYS_HEAD\n", wc) if wc != -1 else -1
    if idx == -1:
        raise SystemExit("Error: PATHWAYS_HEAD env not found in pathways_jobset.tmpl")
    pw = pw[:idx] + secret_env("              ") + pw[idx:]
om = (
    "            - name: workload-container\n              image: {" "{.FullImageName}}\n"
    "              imagePullPolicy: Always\n              securityContext:\n                privileged: true\n"
    "              resources:\n                limits:\n                  cpu: \"24\"\n                  memory: \"100Gi\"\n"
)
nm = om.replace('memory: "100Gi"', 'memory: "190Gi"')
if nm not in pw:
    if om not in pw:
        raise SystemExit("Error: workload-container resources block not found in pathways_jobset.tmpl")
    pw = pw.replace(om, nm, 1)
pw_p.write_text(pw)
PY

# Configure IAM for the service accounts created by cluster-toolkit (retry on concurrent setIamPolicy ETag conflict)
for _sa in "${CLUSTER_NAME:?}-gke-wl-sa" "${CLUSTER_NAME:?}-gke-np-sa"; do
  _iam_ok=0
  for _attempt in 1 2 3 4 5; do
    if gcloud projects add-iam-policy-binding "${PROJECT:?}" \
      --member="serviceAccount:${_sa}@${PROJECT}.iam.gserviceaccount.com" \
      --role="roles/storage.admin" --condition=None --quiet; then
      _iam_ok=1
      break
    fi
    sleep $((_attempt * 5))
  done
  if [ "${_iam_ok}" -ne 1 ]; then
    echo "ERROR: failed to grant roles/storage.admin to ${_sa}@${PROJECT}.iam.gserviceaccount.com" >&2
    exit 1
  fi
done

echo "Waiting for any pending cluster operations to complete..."
OPS_DEADLINE=$((SECONDS + 1800))
while true; do
  OPS=$(gcloud container operations list --project="${PROJECT:?}" --filter="status=RUNNING AND targetLink ~ \"clusters/${CLUSTER_NAME:?}(/|$)\"" --format="value(name)")
  if [ -z "$OPS" ]; then
    break
  fi
  if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
    echo "ERROR: Timed out after 1800s waiting for cluster operations: ${OPS}" >&2
    exit 1
  fi
  echo "Cluster operations still running: ${OPS}. Waiting 15s..."
  sleep 15
done

echo "Waiting for JobSet CRD and Kueue controller to be ready..."
kubectl wait --for=condition=Established crd/jobsets.jobset.x-k8s.io --timeout=300s
if kubectl -n jobset-system get deployment jobset-controller-manager >/dev/null 2>&1; then
  kubectl -n jobset-system rollout status deployment/jobset-controller-manager --timeout=300s
fi
if kubectl -n kueue-system get deployment kueue-controller-manager >/dev/null 2>&1; then
  kubectl -n kueue-system rollout status deployment/kueue-controller-manager --timeout=300s
fi

echo "[$(date)] ==================== Cluster deployment completed. ===================="
