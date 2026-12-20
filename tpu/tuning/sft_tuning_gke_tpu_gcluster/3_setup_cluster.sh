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

echo "[$(date)] ==================== Preparing blueprint workspace ===================="
mkdir -p tmp
cp examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml tmp/gke-tpu-v6e-advanced.yaml
echo "[$(date)] ==================== Blueprint workspace prepared ====================="

echo "[$(date)] ==================== Configuring blueprint... ===================="
python3 - tmp/gke-tpu-v6e-advanced.yaml <<'PY'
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

echo "[$(date)] ==================== Configuring IAM for default Compute SA... ===================="
gcloud services enable compute.googleapis.com --project="${PROJECT:?}"

PROJECT_NUMBER=$(gcloud projects describe "${PROJECT:?}" --format="value(projectNumber)")
BUILD_SA="${PROJECT_NUMBER}-compute@developer.gserviceaccount.com"

add_iam_binding_with_retry() {
  local member="$1"
  local role="$2"
  local max_attempts=5
  local attempt=1
  local delay=2

  until gcloud projects add-iam-policy-binding "${PROJECT:?}" \
      --member="${member}" \
      --role="${role}" --condition=None --quiet > /dev/null; do
    if [ "${attempt}" -ge "${max_attempts}" ]; then
      echo "Error: Failed to grant ${role} to ${member} after ${max_attempts} attempts." >&2
      return 1
    fi
    local sleep_time=$((delay + RANDOM % 3))
    echo "Retrying IAM binding (${role} for ${member}) in ${sleep_time}s... (Attempt $((attempt + 1)) of ${max_attempts})" >&2
    sleep "${sleep_time}"
    delay=$((delay * 2))
    attempt=$((attempt + 1))
  done
}

for role in roles/storage.objectViewer roles/logging.logWriter roles/artifactregistry.writer; do
  add_iam_binding_with_retry "serviceAccount:${BUILD_SA}" "${role}"
done

echo "[$(date)] ==================== Deploying cluster with gcluster... ===================="
./gcluster deploy tmp/gke-tpu-v6e-advanced.yaml \
    --vars "project_id=${PROJECT:?},deployment_name=${CLUSTER_NAME:?},region=${REGION:?},zone=${ZONE:?},num_slices=1,tpu_topology=4x8,authorized_cidr=${AUTHORIZED_CIDR:-0.0.0.0/0},reservation=${RESERVATION:-}" \
    --download-dependencies \
    -l IGNORE \
    --auto-approve -w

# Fetch GKE cluster credentials for kubectl
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT:?}"

# Configure gcluster Defaults
./gcluster job config set project "${PROJECT:?}"
./gcluster job config set cluster "${CLUSTER_NAME:?}"
./gcluster job config set location "${REGION:?}"

# Store Hugging Face token in a Kubernetes Secret and patch gcluster template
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
PY

# Configure Docker credentials required by gcluster job submit
gcloud auth configure-docker gcr.io --quiet
gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet

# Grant storage.admin to GKE service accounts
add_iam_binding_with_retry "serviceAccount:${CLUSTER_NAME:?}-gke-wl-sa@${PROJECT}.iam.gserviceaccount.com" "roles/storage.admin"
add_iam_binding_with_retry "serviceAccount:${CLUSTER_NAME:?}-gke-np-sa@${PROJECT}.iam.gserviceaccount.com" "roles/storage.admin"

echo "[$(date)] ==================== Cluster deployment completed. ===================="

echo "[$(date)] ==================== Waiting for controllers rollouts ===================="
# Wait for deployments to exist before checking rollout status to avoid race conditions
for i in {1..30}; do
  if kubectl get deployment/jobset-controller -n jobset-system &>/dev/null && \
     kubectl get deployment/kueue-controller-manager -n kueue-system &>/dev/null; then
    break
  fi
  sleep 2
done

kubectl rollout status deployment/jobset-controller -n jobset-system --timeout=180s
kubectl rollout status deployment/kueue-controller-manager -n kueue-system --timeout=180s
