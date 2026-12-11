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

# GKE may still be running an operation (e.g. CREATE_NODE_POOL after a client
# timeout or RESIZE_CLUSTER) that causes "Cluster is running incompatible
# operation" (HTTP 400) if delete runs immediately.
wait_for_gke_operations() {
    local ACTIVE_OPS attempt
    echo "Waiting for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
    for ((attempt=1; attempt<=80; attempt++)); do
        if ! ACTIVE_OPS=$(gcloud container operations list \
            --project="${PROJECT_ID}" \
            --location="${CLUSTER_REGION}" \
            --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME}(/|\$)\"" \
            --format="value(name)"); then
            echo "  Warning: failed to list GKE operations (attempt ${attempt}/80), retrying in 15s..." >&2
            sleep 15
            continue
        fi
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
    echo "Deleting node pool '${NODE_POOL_NAME}' (releasing RTX Pro 6000 GPUs)..."
    NODE_POOL_DELETED=false
    for ((delete_attempt=1; delete_attempt<=5; delete_attempt++)); do
        wait_for_gke_operations || true
        DELETE_OUTPUT=""
        if DELETE_OUTPUT=$({
# [START hypercomputer_gpu_infer_llama4scout_g4_delete_node_pool]
            gcloud container node-pools delete "${NODE_POOL_NAME}" \
                --cluster="${CLUSTER_NAME}" \
                --region="${CLUSTER_REGION}" \
                --project="${PROJECT_ID}" \
                --quiet
# [END hypercomputer_gpu_infer_llama4scout_g4_delete_node_pool]
        } 2>&1); then
            [[ -n "${DELETE_OUTPUT}" ]] && echo "${DELETE_OUTPUT}"
            NODE_POOL_DELETED=true
            break
        fi
        echo "${DELETE_OUTPUT}" >&2
        if [[ "${DELETE_OUTPUT}" == *"NOT_FOUND"* ]] || [[ "${DELETE_OUTPUT}" == *"Not found"* ]]; then
            echo "Node pool '${NODE_POOL_NAME}' already deleted or not found."
            NODE_POOL_DELETED=true
            break
        fi
        echo "  Failed to delete node pool '${NODE_POOL_NAME}' (attempt ${delete_attempt}/5)." >&2
        if [[ "${delete_attempt}" -lt 5 ]]; then
            echo "  Retrying in 30s..." >&2
            sleep 30
        fi
    done

    if [[ "${NODE_POOL_DELETED}" == "true" ]]; then
        echo "✓ Node pool deleted."
    else
        echo "Warning: failed to delete node pool '${NODE_POOL_NAME}' after 5 attempts; proceeding to cluster deletion." >&2
    fi
else
    echo "✓ Node pool '${NODE_POOL_NAME}' does not exist."
fi

echo "--------------------------------------------------------"
echo "Step 3: Deleting GKE Cluster (${CLUSTER_NAME})"
echo "--------------------------------------------------------"

if gcloud container clusters describe "${CLUSTER_NAME}" --region "${CLUSTER_REGION}" --project "${PROJECT_ID}" >/dev/null 2>&1; then
    echo "Deleting GKE Cluster '${CLUSTER_NAME}'..."
    CLUSTER_DELETED=false
    for ((delete_attempt=1; delete_attempt<=5; delete_attempt++)); do
        wait_for_gke_operations || true
        DELETE_OUTPUT=""
        if DELETE_OUTPUT=$({
# [START hypercomputer_gpu_infer_llama4scout_g4_delete_gke_cluster]
            gcloud container clusters delete "${CLUSTER_NAME}" \
                --region="${CLUSTER_REGION}" \
                --project="${PROJECT_ID}" \
                --quiet
# [END hypercomputer_gpu_infer_llama4scout_g4_delete_gke_cluster]
        } 2>&1); then
            [[ -n "${DELETE_OUTPUT}" ]] && echo "${DELETE_OUTPUT}"
            CLUSTER_DELETED=true
            break
        fi
        echo "${DELETE_OUTPUT}" >&2
        if [[ "${DELETE_OUTPUT}" == *"NOT_FOUND"* ]] || [[ "${DELETE_OUTPUT}" == *"Not found"* ]]; then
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
        echo "✓ Cluster deleted."
    else
        echo "ERROR: failed to delete cluster '${CLUSTER_NAME}' after 5 attempts." >&2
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

if [[ "${CLEANUP_RC}" -ne 0 ]]; then
    echo "==============================================================================" >&2
    echo "CLEANUP FAILED! One or more critical resources could not be deleted." >&2
    echo "==============================================================================" >&2
    exit "${CLEANUP_RC}"
fi

echo "=============================================================================="
echo "CLEANUP COMPLETED SUCCESSFULLY!"
echo "All GKE clusters, G4 node pools, Docker artifacts, and GCS buckets removed."
echo "=============================================================================="
