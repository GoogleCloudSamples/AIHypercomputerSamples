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

# Create Cloud Storage Bucket if it doesn't exist
if ! gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Creating bucket gs://${GS_BUCKET}..."
  # [START hypercomputer_gpu_train_ray_verl_a4x_create_bucket]
  gcloud storage buckets create "gs://${GS_BUCKET}" \
    --location="${CONTROL_PLANE_REGION}" \
    --project="${PROJECT_ID}" \
    --enable-hierarchical-namespace \
    --uniform-bucket-level-access
  # [END hypercomputer_gpu_train_ray_verl_a4x_create_bucket]
else
  echo "Bucket gs://${GS_BUCKET} already exists."
fi

# Create KSA if it doesn't exist
if ! kubectl get serviceaccount "${KSA_NAME}" -n "${NAMESPACE}" >/dev/null 2>&1; then
  echo "Creating Kubernetes Service Account ${KSA_NAME} in namespace ${NAMESPACE}..."

  # [START hypercomputer_gpu_train_ray_verl_a4x_create_sa]
  kubectl create serviceaccount "${KSA_NAME}" -n "${NAMESPACE}"
  gcloud storage buckets add-iam-policy-binding "gs://${GS_BUCKET}" \
    --project="${PROJECT_ID}" \
    --member="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${PROJECT_ID}.svc.id.goog/subject/ns/${NAMESPACE}/sa/${KSA_NAME}" \
    --role="roles/storage.objectUser"
  # [END hypercomputer_gpu_train_ray_verl_a4x_create_sa]
fi

# Create Hugging Face Token Secret
if kubectl get secret hf-secret -n "${NAMESPACE}" >/dev/null 2>&1; then
  echo "Secret hf-secret already exists. Deleting it..."
  kubectl delete secret hf-secret -n "${NAMESPACE}"
fi
# [START hypercomputer_gpu_train_ray_verl_a4x_hf_secret]
kubectl create secret generic hf-secret -n "${NAMESPACE}" --from-literal=hf_token="${HF_TOKEN}"
# [END hypercomputer_gpu_train_ray_verl_a4x_hf_secret]

# Create Cloud Storage FUSE PV and PVC
echo "Creating Cloud Storage FUSE PV and PVC..."
# [START hypercomputer_gpu_train_ray_verl_a4x_apply_storage]
envsubst < gcsfuse-storage.yaml | kubectl apply -f -
# [END hypercomputer_gpu_train_ray_verl_a4x_apply_storage]

echo "Storage setup complete. Bucket: gs://${GS_BUCKET}"
