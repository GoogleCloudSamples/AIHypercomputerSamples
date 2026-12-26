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

if ! command -v gcloud >/dev/null 2>&1; then
    echo "Error: gcloud CLI is not installed or not in PATH." >&2
    exit 1
fi

CLEANUP_RC=0

# Wait for active GKE ops to avoid HTTP 400 ("incompatible operation") on delete.
wait_for_gke_operations() {
    local ACTIVE_OPS attempt cmd_failures=0
    echo "Waiting for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
    for ((attempt=1; attempt<=80; attempt++)); do
        if ! ACTIVE_OPS=$(command gcloud container operations list \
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

delete_gcloud_resource() {
    local resource_type="${2:-resource}"
    case "${resource_type}" in
        node-pools) resource_type="node pool" ;;
        clusters) resource_type="cluster" ;;
    esac
    local resource_label="${resource_type} '${4:-}'"
    local delete_attempt delete_output

    echo "Deleting ${resource_label}..."
    for ((delete_attempt=1; delete_attempt<=5; delete_attempt++)); do
        if [[ "${1:-}" == "container" ]]; then
            wait_for_gke_operations || true
        fi
        delete_output=""
        if delete_output=$(command gcloud "$@" 2>&1); then
            if [[ -n "${delete_output}" ]]; then
                echo "${delete_output}"
            fi
            echo "Deleted ${resource_label}."
            return 0
        fi
        if grep -qiE 'not[_ ]?found|code=404|does not exist' <<< "${delete_output}"; then
            echo "Skipped ${resource_label}: already deleted or not found."
            return 0
        fi
        echo "${delete_output}" >&2
        echo "  Failed to delete ${resource_label} (attempt ${delete_attempt}/5)." >&2
        if [[ "${delete_attempt}" -lt 5 ]]; then
            echo "  Retrying in 30s..." >&2
            sleep 30
        fi
    done

    echo "ERROR: failed to delete ${resource_label} after 5 attempts." >&2
    CLEANUP_RC=1
    return 0
}

echo "[$(date)] ==================== Deleting Kubernetes workloads and hf-secret ===================="
if command gcloud container clusters get-credentials "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --quiet >/dev/null 2>&1; then
# [START hypercomputer_tpu_infer_gemma4_26b_deploy_cleanup]
envsubst '$RESERVATION_NAME $ZONE $VLLM_IMAGE' < gemma4-26b-multihost-v6e-2x4.yaml | kubectl delete -f - --ignore-not-found || true
kubectl delete secret hf-secret --ignore-not-found || true
# [END hypercomputer_tpu_infer_gemma4_26b_deploy_cleanup]
else
    echo "Cluster '${CLUSTER_NAME}' does not exist or credentials could not be fetched. Skipping Kubernetes workload cleanup."
fi

echo "[$(date)] ==================== Deleting GKE cluster resources ===================="
# Wrap gcloud to add op-wait, retries, and NOT_FOUND handling without altering docs snippets.
gcloud() {
    delete_gcloud_resource "$@"
}

# [START hypercomputer_tpu_infer_gemma4_26b_cluster_cleanup]
gcloud container node-pools delete "${NODE_POOL_NAME}" \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet || true

gcloud container clusters delete "${CLUSTER_NAME}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet
# [END hypercomputer_tpu_infer_gemma4_26b_cluster_cleanup]

unset -f gcloud

if [[ "${CLEANUP_RC}" -ne 0 ]]; then
    echo "[$(date)] ==================== Cleanup failed (exit code ${CLEANUP_RC}) ====================" >&2
    exit "${CLEANUP_RC}"
fi

echo "[$(date)] ==================== Cleanup completed successfully ===================="
