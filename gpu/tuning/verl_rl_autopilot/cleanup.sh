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

set -uo pipefail
SCRIPT_CLEANUP_ERR=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

for _var in PROJECT_ID CONTROL_PLANE_REGION CLUSTER_NAME GS_BUCKET; do
  case "$(printenv "${_var}" 2>/dev/null || true)" in
    ""|YOUR_*)
      printf 'Error: %s is empty or still uses a placeholder; export your environment variables (Step 1) first.\n' "${_var}" >&2
      exit 1
      ;;
  esac
done

echo "=== Starting Cleanup ==="

echo "Deleting Ray Cluster (if exists)..."
# [START hypercomputer_gpu_train_ray_verl_auto_delete_ray]
kubectl delete raycluster b200-ray-cluster-dranet -n "${NAMESPACE:-default}" --timeout=30s --ignore-not-found=true
# [END hypercomputer_gpu_train_ray_verl_auto_delete_ray]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

echo "Deleting GCS FUSE Storage, data-prep Job, Secret, and Service Account..."
if [ -f "gcsfuse-storage.yaml" ]; then
  # [START hypercomputer_gpu_train_ray_verl_auto_delete_gcsfuse]
  (
    err=0
    : "${GS_BUCKET:?Set GS_BUCKET first}"
    kubectl delete job data-prep-job -n "${NAMESPACE:-default}" --ignore-not-found=true || err=1
    envsubst '${GS_BUCKET}' < "gcsfuse-storage.yaml" | kubectl delete -n "${NAMESPACE:-default}" --timeout=30s -f - --ignore-not-found=true || err=1
    kubectl delete secret hf-secret -n "${NAMESPACE:-default}" --ignore-not-found=true || err=1
    [ -z "${KSA_NAME:-}" ] || kubectl delete serviceaccount "${KSA_NAME}" -n "${NAMESPACE:-default}" --ignore-not-found=true || err=1
    exit "${err}"
  )
  # [END hypercomputer_gpu_train_ray_verl_auto_delete_gcsfuse]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

echo "Deleting DRANET resources..."
# [START hypercomputer_gpu_train_ray_verl_auto_delete_dranet]
(
  err=0
  kubectl delete -n "${NAMESPACE:-default}" -f "resourceclaim-dranet.yaml" --ignore-not-found=true || err=1
  kubectl delete -f "computeclass-dranet.yaml" --ignore-not-found=true || err=1
  exit "${err}"
)
# [END hypercomputer_gpu_train_ray_verl_auto_delete_dranet]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

echo "Deleting GCS Bucket gs://${GS_BUCKET:-}..."
if [ -n "${GS_BUCKET:-}" ]; then
  if _desc_err="$(gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" 2>&1 >/dev/null)"; then
    # [START hypercomputer_gpu_train_ray_verl_auto_delete_bucket]
    gcloud storage rm -r "gs://${GS_BUCKET:?Set GS_BUCKET first}" --project="${PROJECT_ID:?Set PROJECT_ID first}" --quiet || {
      echo "First deletion attempt failed. Retrying in 5 seconds..."
      sleep 5
      gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID}" --quiet
    }
    # [END hypercomputer_gpu_train_ray_verl_auto_delete_bucket]
    [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        echo "Bucket gs://${GS_BUCKET} not found; skipping."
        ;;
      *)
        printf 'Error checking bucket gs://%s:\n%s\n' "${GS_BUCKET}" "${_desc_err}" >&2
        SCRIPT_CLEANUP_ERR=1
        ;;
    esac
  fi
fi

echo "Deleting GKE Cluster ${CLUSTER_NAME:-}..."
if [ -n "${CLUSTER_NAME:-}" ] && [ -n "${CONTROL_PLANE_REGION:-}" ] && [ -n "${PROJECT_ID:-}" ]; then
  # [START hypercomputer_gpu_train_ray_verl_auto_delete_cluster]
  if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME:?Set CLUSTER_NAME first}" --location="${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}" --project="${PROJECT_ID:?Set PROJECT_ID first}" 2>&1 >/dev/null)"; then
    POD_RANGE="$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --format="value(ipAllocationPolicy.clusterSecondaryRangeName)" 2>/dev/null || true)"
    if [ -n "${POD_RANGE}" ]; then
      export HASH="${POD_RANGE##*-}"
      echo "Saved cluster hash for ANP network cleanup: ${HASH}"
    fi
    gcloud container clusters delete "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*[Nn]"ot found"*|*"does not exist"*) echo "Cluster ${CLUSTER_NAME} not found; skipping." ;;
      *) echo "${_desc_err}" >&2; false ;;
    esac
  fi
  # [END hypercomputer_gpu_train_ray_verl_auto_delete_cluster]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

# Run network cleanup after GKE cluster is deleted (so subnets are not in use)
if [ -f "${SCRIPT_DIR}/cleanup_networks.sh" ]; then
  # [START hypercomputer_gpu_train_ray_verl_auto_delete_networks]
  ./cleanup_networks.sh
  # [END hypercomputer_gpu_train_ray_verl_auto_delete_networks]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

echo "Deleting local files and directories..."
rm -rf "${SCRIPT_DIR}/env"

if [ "${SCRIPT_CLEANUP_ERR}" -ne 0 ]; then
  echo "=== Cleanup finished with errors; inspect output above. ===" >&2
  exit 1
fi
echo "=== Cleanup Complete ==="
