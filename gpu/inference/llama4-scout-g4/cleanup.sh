#!/bin/bash
#
#   Copyright 2026 Google LLC
#
#   Licensed under the Apache License, Version 2.0 (the "License");
#   you may not use this file except in compliance with the License.
#   You may obtain a copy of the License at
#
#       http://www.apache.org/licenses/LICENSE-2.0
#
#   Unless required by applicable law or agreed to in writing, software
#   distributed under the License is distributed on an "AS IS" BASIS,
#   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
#   See the License for the specific language governing permissions and
#   limitations under the License.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELEASE_NAME="${USER}-serving-llama-4-g4"
REPO_NAME=$(basename "${ARTIFACT_REGISTRY}")
CLEANUP_RC=0

# Waits for active GKE cluster operations to finish so subsequent deletes don't conflict.
GKE_OPS_WAIT_TIMEOUT_SECONDS="${GKE_OPS_WAIT_TIMEOUT_SECONDS:-2700}" # 45 min to cover a stocked-out CREATE_NODE_POOL, if happens
GKE_OPS_POLL_INTERVAL_SECONDS=30

wait_for_cluster_operations() {
    echo "Waiting up to ${GKE_OPS_WAIT_TIMEOUT_SECONDS}s for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
    local active_ops
    local start=${SECONDS}
    while (( SECONDS - start < GKE_OPS_WAIT_TIMEOUT_SECONDS )); do
        if ! active_ops=$(gcloud container operations list \
            --project="${PROJECT_ID}" \
            --location="${CLUSTER_REGION}" \
            --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME}(/|$)\"" \
            --format="value(name)" 2>/dev/null); then
            echo "Warning: failed to list GKE operations, retrying in ${GKE_OPS_POLL_INTERVAL_SECONDS}s..."
            sleep "${GKE_OPS_POLL_INTERVAL_SECONDS}"
            continue
        fi
        if [[ -z "${active_ops}" ]]; then
            echo "No active GKE operations on ${CLUSTER_NAME}."
            return 0
        fi
        echo "GKE operations still in progress, waiting ${GKE_OPS_POLL_INTERVAL_SECONDS}s..."
        sleep "${GKE_OPS_POLL_INTERVAL_SECONDS}"
    done
    echo "Warning: GKE operations still running after ${GKE_OPS_WAIT_TIMEOUT_SECONDS}s; attempting delete anyway."
}

# Runs a GKE delete command and retries it on any failure
GKE_DELETE_MAX_ATTEMPTS="${GKE_DELETE_MAX_ATTEMPTS:-5}"

retry_gke_delete() {
    local attempt rc output_file
    output_file=$(mktemp)
    for (( attempt = 1; attempt <= GKE_DELETE_MAX_ATTEMPTS; attempt++ )); do
        # Runs the command passed to the function
        # Save the output to a file (to check for 404 below), then print it.
        "$@" > "${output_file}" 2>&1 && rc=0 || rc=$?
        cat "${output_file}"
        if (( rc == 0 )); then
            rm -f "${output_file}"
            return 0
        fi
        if grep -q "code=404" "${output_file}"; then
            echo "Resource already deleted (404). Nothing to do."
            rm -f "${output_file}"
            return 0
        fi
        echo "Attempt ${attempt}/${GKE_DELETE_MAX_ATTEMPTS} failed (exit code ${rc})." >&2
        if (( attempt < GKE_DELETE_MAX_ATTEMPTS )); then
            sleep "${GKE_OPS_POLL_INTERVAL_SECONDS}"
            wait_for_cluster_operations
        fi
    done
    rm -f "${output_file}"
    echo "Error: delete still failing after ${GKE_DELETE_MAX_ATTEMPTS} attempts." >&2
    return "${rc}"
}

delete_node_pool() {
# [START hypercomputer_gpu_infer_llama4scout_g4_delete_node_pool]
    gcloud container node-pools delete "${NODE_POOL_NAME}" \
        --cluster="${CLUSTER_NAME}" \
        --region="${CLUSTER_REGION}" \
        --project="${PROJECT_ID}" \
        --quiet
# [END hypercomputer_gpu_infer_llama4scout_g4_delete_node_pool]
}

delete_cluster() {
# [START hypercomputer_gpu_infer_llama4scout_g4_delete_gke_cluster]
    gcloud container clusters delete "${CLUSTER_NAME}" \
        --region="${CLUSTER_REGION}" \
        --project="${PROJECT_ID}" \
        --quiet
# [END hypercomputer_gpu_infer_llama4scout_g4_delete_gke_cluster]
}

echo "=============================================================================="
echo "STARTING COMPLETE CLEANUP OF LLAMA 4 / G4 (RTX Pro 6000) INFRASTRUCTURE"
echo "Project:     ${PROJECT_ID}"
echo "Region/Zone: ${REGION} / ${ZONE}"
echo "Cluster:     ${CLUSTER_NAME}"
echo "Node Pool:   ${NODE_POOL_NAME}"
echo "Bucket:      gs://${GCS_BUCKET}"
echo "Repository:  ${REPO_NAME}"
echo "=============================================================================="

if [[ -t 0 ]]; then
    read -p "Are you sure you want to delete ALL these G4 resources? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        echo "Cleanup cancelled."
        exit 0
    fi
fi

echo "--------------------------------------------------------"
echo "Step 0 : Removing port forwarding on port 8000"
echo "--------------------------------------------------------"

pkill -9 -f "kubectl" 2>/dev/null || true
wait 2>/dev/null || true

echo "✓ Port forwarding removed."

echo "--------------------------------------------------------"
echo "Step 1: Removing Helm Release and Kubernetes Resources"
echo "--------------------------------------------------------"

if gcloud container clusters describe "$CLUSTER_NAME" --region "$CLUSTER_REGION" --project "$PROJECT_ID" >/dev/null 2>&1; then
    echo "Fetching credentials for cluster cleanup..."
    gcloud container clusters get-credentials "$CLUSTER_NAME" --region "$CLUSTER_REGION" --project "${PROJECT_ID}" --quiet 2>/dev/null || true

    echo "Uninstalling Helm release: ${RELEASE_NAME}..."
    helm uninstall "${RELEASE_NAME}" 2>/dev/null || true

    echo "Deleting deployments and secrets..."
    kubectl delete deployment -l "app.kubernetes.io/instance=${RELEASE_NAME}" --force --grace-period=0 2>/dev/null || true
    kubectl delete configmap "${RELEASE_NAME}-launcher" "${RELEASE_NAME}-config" 2>/dev/null || true
    kubectl delete secret hf-secret 2>/dev/null || true
    echo "✓ Kubernetes workloads cleaned up."
else
    echo "✓ Cluster not active or inaccessible. Skipping K8s workloads cleanup."
fi

echo "--------------------------------------------------------"
echo "Step 2: Deleting GKE Node Pool (${NODE_POOL_NAME})"
echo "--------------------------------------------------------"

if gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster "${CLUSTER_NAME}" --region "${CLUSTER_REGION}" --project "${PROJECT_ID}" >/dev/null 2>&1; then
    wait_for_cluster_operations
    echo "Deleting node pool '${NODE_POOL_NAME}' (releasing RTX Pro 6000 GPUs)..."
    if retry_gke_delete delete_node_pool; then
        echo "✓ Node pool deleted."
    else
        # Not fatal: deleting the cluster below also deletes its node pools.
        echo "Warning: failed to delete node pool '${NODE_POOL_NAME}'; proceeding to cluster deletion." >&2
    fi
else
    echo "✓ Node pool '${NODE_POOL_NAME}' does not exist."
fi

echo "--------------------------------------------------------"
echo "Step 3: Deleting GKE Cluster (${CLUSTER_NAME})"
echo "--------------------------------------------------------"

if gcloud container clusters describe "${CLUSTER_NAME}" --region "${CLUSTER_REGION}" --project "${PROJECT_ID}" >/dev/null 2>&1; then
    wait_for_cluster_operations
    echo "Deleting GKE Cluster '${CLUSTER_NAME}'..."
    if retry_gke_delete delete_cluster; then
        echo "✓ Cluster deleted."
    else
        echo "ERROR: failed to delete cluster '${CLUSTER_NAME}'." >&2
        CLEANUP_RC=1
    fi
else
    echo "✓ Cluster '${CLUSTER_NAME}' does not exist."
fi

echo "--------------------------------------------------------"
echo "Step 4: Deleting Artifact Registry Repository (${REPO_NAME})"
echo "--------------------------------------------------------"

if gcloud artifacts repositories describe "${REPO_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    echo "Deleting Artifact Registry repository '${REPO_NAME}' and all container images..."
# [START hypercomputer_gpu_infer_llama4scout_g4_delete_ar]
    gcloud artifacts repositories delete "${REPO_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" \
        --quiet
# [END hypercomputer_gpu_infer_llama4scout_g4_delete_ar]

    echo "✓ Artifact Registry repository deleted."
else
    echo "✓ Artifact Registry repository '${REPO_NAME}' does not exist."
fi

echo "--------------------------------------------------------"
echo "Step 5: Deleting Cloud Storage Bucket (gs://${GCS_BUCKET})"
echo "--------------------------------------------------------"

if [ -n "${GCS_BUCKET:-}" ] && gcloud storage buckets describe "gs://${GCS_BUCKET}" >/dev/null 2>&1; then
    echo "Cleaning bucket contents and deleting gs://${GCS_BUCKET}..."
    gcloud storage rm --recursive "gs://${GCS_BUCKET}" --quiet 2>/dev/null || true
    echo "✓ Bucket deleted."
else
    echo "✓ Bucket gs://${GCS_BUCKET} does not exist or was not specified."
fi

echo "--------------------------------------------------------"
echo "Step 6: Cleaning Local Workspace Files & Tunnels"
echo "--------------------------------------------------------"

BUILD_DIR="${SCRIPT_DIR}/build_rtx6000"
if [[ -d "$BUILD_DIR" ]]; then
    rm -rf "$BUILD_DIR"
    echo "✓ Deleted local build directory: ${BUILD_DIR}"
fi

if (( CLEANUP_RC != 0 )); then
    echo "==============================================================================" >&2
    echo "CLEANUP FAILED! The GKE cluster '${CLUSTER_NAME}' could not be deleted." >&2
    echo "==============================================================================" >&2
    exit "${CLEANUP_RC}"
fi

echo "=============================================================================="
echo "CLEANUP COMPLETED SUCCESSFULLY!"
echo "All GKE clusters, G4 node pools, Docker artifacts, and GCS buckets removed."
echo "=============================================================================="
