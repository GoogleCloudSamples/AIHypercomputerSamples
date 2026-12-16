#!/bin/bash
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

CLEANUP_RC=0

# Wait for active GKE ops to avoid HTTP 400 ("incompatible operation") on delete.
wait_for_gke_operations() {
    local ACTIVE_OPS attempt cmd_failures=0
    echo "Waiting for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
    for ((attempt=1; attempt<=80; attempt++)); do
        if ! ACTIVE_OPS=$(gcloud container operations list \
            --project="${PROJECT_ID}" \
            --location="${REGION}" \
            --filter="status!=DONE AND targetLink ~ '/clusters/${CLUSTER_NAME}(/|$)'" \
            --format="value(name)"); then
            cmd_failures=$((cmd_failures + 1))
            if [[ "${cmd_failures}" -ge 5 ]]; then
                echo "  Error: failed to list GKE operations 5 consecutive times. Aborting wait." >&2
                return 1
            fi
            echo "  Warning: failed to list GKE operations (attempt ${attempt}/80), retrying in 15s..." >&2
            sleep 15
            continue
        fi
        cmd_failures=0
        if [[ -z "${ACTIVE_OPS}" ]]; then
            echo "No active GKE operations on ${CLUSTER_NAME}."
            return 0
        fi
        echo "  Active operation(s): ${ACTIVE_OPS//$'\n'/, } (attempt ${attempt}/80), waiting 15s..."
        sleep 15
    done
    echo "  Warning: timed out waiting for GKE operations on ${CLUSTER_NAME} to finish." >&2
    return 1
}

echo "[$(date)] ==================== Deleting the model deployment and hf-secret ===================="
if gcloud container clusters get-credentials "${CLUSTER_NAME}" --region="${REGION}" --project="${PROJECT_ID}" --quiet >/dev/null 2>&1; then
    {
# [START hypercomputer_gpu_infer_gptoss120b_deploy_cleanup]
        envsubst < vllm-gpt-oss-120b.yaml | kubectl delete -f - --ignore-not-found
        kubectl delete secret hf-secret --ignore-not-found
# [END hypercomputer_gpu_infer_gptoss120b_deploy_cleanup]
    } || true
else
    echo "Cluster '${CLUSTER_NAME}' does not exist or credentials could not be fetched. Skipping Kubernetes workload cleanup."
fi

echo "[$(date)] ==================== Deleting the bucket ===================="
BUCKET_DELETE_OUTPUT=""
if BUCKET_DELETE_OUTPUT=$({
# [START hypercomputer_gpu_infer_gptoss120b_bucket_cleanup]
    gcloud storage rm --recursive "gs://${GCS_BUCKET}"
# [END hypercomputer_gpu_infer_gptoss120b_bucket_cleanup]
} 2>&1); then
    [[ -n "${BUCKET_DELETE_OUTPUT}" ]] && echo "${BUCKET_DELETE_OUTPUT}"
    echo "Bucket gs://${GCS_BUCKET} deleted."
else
    echo "${BUCKET_DELETE_OUTPUT}" >&2
    if grep -qiE 'not[_ ]?found|code=404|matched no objects|does not exist' <<< "${BUCKET_DELETE_OUTPUT}"; then
        echo "Bucket gs://${GCS_BUCKET} already deleted or not found."
    else
        echo "ERROR: failed to delete bucket gs://${GCS_BUCKET}." >&2
        CLEANUP_RC=1
    fi
fi

echo "[$(date)] ==================== Deleting the cluster ===================="
CLUSTER_DELETED=false
for ((delete_attempt=1; delete_attempt<=5; delete_attempt++)); do
    wait_for_gke_operations || true
    DELETE_OUTPUT=""
    if DELETE_OUTPUT=$({
# [START hypercomputer_gpu_infer_gptoss120b_cluster_cleanup]
        gcloud container clusters delete "${CLUSTER_NAME}" \
            --region="${REGION}" \
            --project="${PROJECT_ID}" \
            --quiet
# [END hypercomputer_gpu_infer_gptoss120b_cluster_cleanup]
    } 2>&1); then
        [[ -n "${DELETE_OUTPUT}" ]] && echo "${DELETE_OUTPUT}"
        CLUSTER_DELETED=true
        break
    fi
    echo "${DELETE_OUTPUT}" >&2
    if grep -qiE 'not[_ ]?found|code=404' <<< "${DELETE_OUTPUT}"; then
        echo "Cluster '${CLUSTER_NAME}' already deleted or not found."
        CLUSTER_DELETED=true
        break
    fi
    echo "  Failed to delete cluster '${CLUSTER_NAME}' (attempt ${delete_attempt}/5)." >&2
    if [[ "${delete_attempt}" -lt 5 ]]; then
        echo "  Retrying in 30s..." >&2
        sleep 30
    fi
done

if [[ "${CLUSTER_DELETED}" == "true" ]]; then
    echo "Cluster '${CLUSTER_NAME}' deleted."
else
    echo "ERROR: failed to delete cluster '${CLUSTER_NAME}' after 5 attempts." >&2
    CLEANUP_RC=1
fi

if [[ "${CLEANUP_RC}" -ne 0 ]]; then
    echo "[$(date)] ==================== Cleanup failed (exit code ${CLEANUP_RC}) ====================" >&2
    exit "${CLEANUP_RC}"
fi

echo "[$(date)] ==================== Cleanup completed successfully ===================="
