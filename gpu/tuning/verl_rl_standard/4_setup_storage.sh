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

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Prepare your environment) first.\n' >&2
    return 1
  fi
}

_aihc_require_env "pt-cuj-008-standard"

# Create GCS Bucket if it doesn't exist
# [START hypercomputer_gpu_train_ray_verl_std_create_bucket]
if ! gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://${GS_BUCKET}" \
    --location="${CONTROL_PLANE_REGION}" \
    --project="${PROJECT_ID}" \
    --enable-hierarchical-namespace \
    --uniform-bucket-level-access
else
  echo "Bucket gs://${GS_BUCKET} already exists."
fi
# [END hypercomputer_gpu_train_ray_verl_std_create_bucket]

# Create KSA and bind it to the bucket using Workload Identity (direct binding)
echo "Creating Kubernetes Service Account ${KSA_NAME} and binding to bucket gs://${GS_BUCKET}..."
# [START hypercomputer_gpu_train_ray_verl_std_bind_iam]
kubectl create serviceaccount "${KSA_NAME}" -n "${NAMESPACE}" \
  --dry-run=client -o yaml | kubectl apply -f -
PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID}" --format="value(projectNumber)")"
gcloud storage buckets add-iam-policy-binding "gs://${GS_BUCKET}" \
    --member="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${PROJECT_ID}.svc.id.goog/subject/ns/${NAMESPACE}/sa/${KSA_NAME}" \
    --role="roles/storage.objectUser" \
    --project="${PROJECT_ID}"
# [END hypercomputer_gpu_train_ray_verl_std_bind_iam]

# Create or update Hugging Face Token Secret (server-side apply avoids storing the secret in annotations)
# [START hypercomputer_gpu_train_ray_verl_std_hf_secret]
kubectl create secret generic hf-secret \
  -n "${NAMESPACE:?NAMESPACE is not set}" \
  --from-literal=hf_token="${HF_TOKEN:?HF_TOKEN is not set}" \
  --dry-run=client -o yaml | \
  kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -
# [END hypercomputer_gpu_train_ray_verl_std_hf_secret]

# Create GCS fuse PV and PVC
echo "Creating GCS fuse PV and PVC..."
# [START hypercomputer_gpu_train_ray_verl_std_apply_storage]
envsubst '${GS_BUCKET}' < gcsfuse-storage.yaml | kubectl apply -n "${NAMESPACE}" -f -
# [END hypercomputer_gpu_train_ray_verl_std_apply_storage]

echo "Storage setup complete. Bucket: gs://${GS_BUCKET}"
