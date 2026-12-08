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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

if [ -f "0_env.sh" ]; then
  source 0_env.sh 2>/dev/null || true
fi

echo "=== Starting Cleanup ==="

echo "Deleting RayCluster gb200-ray-cluster..."
# [START hypercomputer_gpu_train_ray_verl_a4x_delete_ray]
kubectl delete raycluster gb200-ray-cluster -n "${NAMESPACE:-default}" --ignore-not-found=true || true
# [END hypercomputer_gpu_train_ray_verl_a4x_delete_ray]

echo "Deleting ComputeDomain and RDMA ResourceClaimTemplate..."
# [START hypercomputer_gpu_train_ray_verl_a4x_delete_compute_domain]
kubectl delete computedomain verl-compute-domain -n "${NAMESPACE:-default}" --ignore-not-found=true || true
kubectl delete resourceclaimtemplate verl-rdma-nic -n "${NAMESPACE:-default}" --ignore-not-found=true || true
# [END hypercomputer_gpu_train_ray_verl_a4x_delete_compute_domain]

echo "Deleting Cloud Storage FUSE resources, secrets, and service accounts..."
if [ -f "gcsfuse-storage.yaml" ]; then
  # [START hypercomputer_gpu_train_ray_verl_a4x_delete_gcsfuse]
  envsubst < "gcsfuse-storage.yaml" | kubectl delete --timeout=30s -f - --ignore-not-found=true || true
  # [END hypercomputer_gpu_train_ray_verl_a4x_delete_gcsfuse]
fi
kubectl delete secret hf-secret -n "${NAMESPACE:-default}" --ignore-not-found=true || true
if [ -n "${KSA_NAME:-}" ]; then
  kubectl delete serviceaccount "${KSA_NAME}" -n "${NAMESPACE:-default}" --ignore-not-found=true || true
fi

echo "Deleting Cloud Storage bucket gs://${GS_BUCKET:-}..."
if [ -n "${GS_BUCKET:-}" ] && gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" >/dev/null 2>&1; then
  # [START hypercomputer_gpu_train_ray_verl_a4x_delete_bucket]
  gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" --quiet || {
    echo "First deletion attempt failed. Retrying in 5 seconds..."
    sleep 5
    gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" --quiet
  } || true
  # [END hypercomputer_gpu_train_ray_verl_a4x_delete_bucket]
fi

echo "Deleting GKE Cluster ${CLUSTER_NAME:-}..."
if [ -n "${CLUSTER_NAME:-}" ] && [ -n "${CONTROL_PLANE_REGION:-}" ]; then
  # [START hypercomputer_gpu_train_ray_verl_a4x_delete_cluster]
  gcloud container clusters delete "${CLUSTER_NAME}" \
    --location="${CONTROL_PLANE_REGION}" \
    --project="${PROJECT_ID:-$(gcloud config get project)}" \
    --quiet || true
  # [END hypercomputer_gpu_train_ray_verl_a4x_delete_cluster]
fi

echo "Deleting local temporary directories..."
rm -rf "${SCRIPT_DIR}/.venv" "${SCRIPT_DIR}/verl" "${SCRIPT_DIR}/Qwen3.8-27B"

echo "=== Cleanup Complete ==="
