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

# 1. Build and Submit
if [ ! -f cloudbuild.yaml ]; then
    echo "Error: run this script from the directory containing cloudbuild.yaml." >&2
    exit 1
fi
# [START hypercomputer_gpu_tune_gemma4_gke_build_submit]
gcloud builds submit . \
    --project="${PROJECT_ID:?}" \
    --substitutions=_ARTIFACT_REPO_LOCATION="${ARTIFACT_REPO_LOCATION:?}"
# [END hypercomputer_gpu_tune_gemma4_gke_build_submit]
echo "[$(date)] ==================== Build finished. ===================="

# 2. Set image name for the job template
# [START hypercomputer_gpu_tune_gemma4_gke_set_image_url]
IMAGE_REGISTRY="${ARTIFACT_REPO_LOCATION:?}-docker.pkg.dev/${PROJECT_ID:?}"
export IMAGE_URL="${IMAGE_REGISTRY}/gemma/finetune-gemma-gpu:2.0.0"
# [END hypercomputer_gpu_tune_gemma4_gke_set_image_url]

# 3. Deploy Job
# [START hypercomputer_gpu_tune_gemma4_gke_deploy_job]
: "${IMAGE_URL:?}" "${RESERVATION:?}" && \
kubectl delete job finetune-job --ignore-not-found=true && \
envsubst '${IMAGE_URL} ${RESERVATION}' < finetune.yaml | kubectl apply -f -
# [END hypercomputer_gpu_tune_gemma4_gke_deploy_job]
[ "$?" -eq 0 ] || exit 1
echo "[$(date)] ==================== Job deployed. ===================="

# 4. Monitor Job
WAIT_TIMEOUT_SECONDS=14400
WAIT_START_SECONDS="${SECONDS}"
JOB_COMPLETED=false
echo "Waiting for finetune-job to complete (timeout: ${WAIT_TIMEOUT_SECONDS}s)..."
while true; do
    if [[ "$(kubectl get job finetune-job -o jsonpath='{.status.conditions[?(@.type=="Complete")].status}' 2>/dev/null || true)" == "True" ]]; then
        JOB_COMPLETED=true
        break
    fi
    if [[ "$(kubectl get job finetune-job -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" == "True" ]]; then
        echo "Error: finetune-job entered Failed state." >&2
        break
    fi
    if (( SECONDS - WAIT_START_SECONDS >= WAIT_TIMEOUT_SECONDS )); then
        echo "Error: timed out after ${WAIT_TIMEOUT_SECONDS}s waiting for finetune-job to complete." >&2
        break
    fi
    sleep 30
done
if [[ "${JOB_COMPLETED}" != "true" ]]; then
    echo "Fetching status and logs..."
    kubectl describe job finetune-job || true
    kubectl describe pods -l job-name=finetune-job || true
    kubectl logs jobs/finetune-job --tail=200 || true
    exit 1
fi
echo "[$(date)] ==================== Job completed. ==================="
