#!/bin/bash
#
#  Copyright 2026 Google LLC
#
#  Licensed under the Apache License, Version 2.0 (the "License");
#  you may not use this file except in compliance with the License.
#  You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
#  Unless required by applicable law or agreed to in writing, software
#  distributed under the License is distributed on an "AS IS" BASIS,
#  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
#  See the License for the specific language governing permissions and
#  limitations under the License.

set -euo pipefail

# 0. Preflight checks
echo "[$(date)] ==================== Running preflight checks... ===================="
# [START hypercomputer_gpu_tune_gemma4_multihost_gke_preflight]
if [ "${USE_FLEX_START:-false}" != "true" ] && [ "${USE_SPOT:-false}" != "true" ] && \
   [ -n "${RESERVATION:-}" ] && [[ "${RESERVATION}" != YOUR_* && "${RESERVATION}" != "none" && "${RESERVATION}" != */* ]]; then
  gcloud compute reservations list \
      --filter="name='${RESERVATION}' AND zone~'/zones/${CLUSTER_REGION:?}-[a-z0-9]+$'" \
      --project="${PROJECT_ID:?}" \
      --format="value(name)" | grep -Fxq "${RESERVATION}"
fi
HF_WHOAMI="$(curl -fsS -H "Authorization: Bearer ${HF_TOKEN:?}" https://huggingface.co/api/whoami-v2)"
if [ "$(printf '%s' "${HF_WHOAMI}" | python3 -c "import json, sys; print(json.load(sys.stdin).get('auth', {}).get('accessToken', {}).get('role', ''))")" = "read" ]; then
  echo "Warning: HF_TOKEN is read-only; a write token is required to push adapters to Hugging Face Hub." >&2
fi
unset HF_WHOAMI
curl -fsS -o /dev/null -H "Authorization: Bearer ${HF_TOKEN}" https://huggingface.co/api/models/google/gemma-4-31b-it
# [END hypercomputer_gpu_tune_gemma4_multihost_gke_preflight]
echo "[$(date)] ==================== Preflight checks passed. ===================="

# 1. Create Cluster
echo "[$(date)] ==================== Creating Cluster... ===================="
# [START hypercomputer_gpu_tune_gemma4_multihost_gke_create_cluster]
if ! gcloud container clusters describe "${CLUSTER_NAME:?}" \
    --project="${PROJECT_ID:?}" \
    --location="${CLUSTER_REGION:?}" >/dev/null 2>&1; then
  gcloud container clusters create-auto "${CLUSTER_NAME}" \
      --project="${PROJECT_ID}" \
      --location="${CLUSTER_REGION}"
fi
# [END hypercomputer_gpu_tune_gemma4_multihost_gke_create_cluster]
echo "[$(date)] ==================== Cluster created. ===================="

# 2. Get Creds
# [START hypercomputer_gpu_tune_gemma4_multihost_gke_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
    --project="${PROJECT_ID:?}" \
    --location="${CLUSTER_REGION:?}"
# [END hypercomputer_gpu_tune_gemma4_multihost_gke_get_creds]
echo "[$(date)] ==================== Credentials got. ===================="

# 3. Create HF Secret
# [START hypercomputer_gpu_tune_gemma4_multihost_gke_create_secret]
kubectl create secret generic hf-secret \
    --from-literal=hf_api_token="${HF_TOKEN:?}" \
    --dry-run=client -o yaml | kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -
# [END hypercomputer_gpu_tune_gemma4_multihost_gke_create_secret]
echo "[$(date)] ==================== Secret created. ===================="

# 4. Create Artifact Registry
# [START hypercomputer_gpu_tune_gemma4_multihost_gke_create_repo]
if ! gcloud artifacts repositories describe gemma \
    --location="${ARTIFACT_REPO_LOCATION:?}" \
    --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  gcloud artifacts repositories create gemma \
      --repository-format=docker \
      --location="${ARTIFACT_REPO_LOCATION}" \
      --project="${PROJECT_ID}" \
      --description="Repository for Gemma fine tuning workload containers"
fi
# [END hypercomputer_gpu_tune_gemma4_multihost_gke_create_repo]
echo "[$(date)] ==================== Artifact Registry Repository created. ===================="

# 5. Install JobSet CRDs
# [START hypercomputer_gpu_tune_gemma4_multihost_gke_install_jobset]
kubectl apply --server-side \
    -f https://github.com/kubernetes-sigs/jobset/releases/download/v0.12.0/manifests.yaml

# Wait for JobSet controller webhook to become ready to prevent intermittent failures during deploy
kubectl rollout status deployment/jobset-controller-manager -n jobset-system --timeout=600s
kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s validatingwebhookconfiguration/jobset-validating-webhook-configuration
kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s mutatingwebhookconfiguration/jobset-mutating-webhook-configuration
# [END hypercomputer_gpu_tune_gemma4_multihost_gke_install_jobset]
echo "[$(date)] ==================== JobSet CRDs installed. ===================="
