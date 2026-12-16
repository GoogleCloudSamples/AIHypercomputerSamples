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

# Load persisted non-secret environment if not already exported (never load
# the repo's placeholder 0_env.sh template, which would overwrite user values).
if [ "${AIHC_SKIP_ENV_VALIDATE:-0}" != "1" ]; then
  if ! _aihc_require_env "verl-rl-autopilot"; then
    exit 1
  fi
  for _var in PROJECT_ID CONTROL_PLANE_REGION CLUSTER_NAME GS_BUCKET; do
    _val="$(printenv "${_var}" 2>/dev/null || true)"
    case "${_val}" in
      ""|YOUR_*)
        printf 'Error: %s is empty or still uses an unreplaced placeholder; aborting cleanup.\n' "${_var}" >&2
        exit 1
        ;;
    esac
  done
fi

echo "=== Starting Cleanup ==="

echo "Deleting Ray Cluster (if exists)..."
# [START hypercomputer_gpu_train_ray_verl_auto_delete_ray]
{ [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"; } && \
  _aihc_require_env "verl-rl-autopilot" && \
  kubectl delete raycluster b200-ray-cluster-dranet -n "${NAMESPACE:-default}" --timeout=30s --ignore-not-found=true
# [END hypercomputer_gpu_train_ray_verl_auto_delete_ray]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

echo "Deleting GCS FUSE Storage, data-prep Job, Secret, and Service Account..."
if [ -f "gcsfuse-storage.yaml" ]; then
  # [START hypercomputer_gpu_train_ray_verl_auto_delete_gcsfuse]
  { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"; } && \
    _aihc_require_env "verl-rl-autopilot" && {
    _cleanup_err=0
    kubectl delete job data-prep-job -n "${NAMESPACE:-default}" --ignore-not-found=true || _cleanup_err=1
    envsubst '${GS_BUCKET}' < "gcsfuse-storage.yaml" | kubectl delete -n "${NAMESPACE:-default}" --timeout=30s -f - --ignore-not-found=true || _cleanup_err=1
    kubectl delete secret hf-secret -n "${NAMESPACE:-default}" --ignore-not-found=true || _cleanup_err=1
    if [ -n "${KSA_NAME:-}" ]; then
      kubectl delete serviceaccount "${KSA_NAME}" -n "${NAMESPACE:-default}" --ignore-not-found=true || _cleanup_err=1
    fi
    [ "${_cleanup_err}" -eq 0 ]
  }
  # [END hypercomputer_gpu_train_ray_verl_auto_delete_gcsfuse]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

echo "Deleting DRANET resources..."
# [START hypercomputer_gpu_train_ray_verl_auto_delete_dranet]
{ [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"; } && \
  _aihc_require_env "verl-rl-autopilot" && {
  _dranet_err=0
  kubectl delete -n "${NAMESPACE:-default}" -f "resourceclaim-dranet.yaml" --ignore-not-found=true || _dranet_err=1
  kubectl delete -f "computeclass-dranet.yaml" --ignore-not-found=true || _dranet_err=1
  [ "${_dranet_err}" -eq 0 ]
}
# [END hypercomputer_gpu_train_ray_verl_auto_delete_dranet]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

echo "Deleting GCS Bucket gs://${GS_BUCKET:-}..."
if [ -n "${GS_BUCKET:-}" ]; then
  if _desc_err="$(gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" 2>&1 >/dev/null)"; then
    # [START hypercomputer_gpu_train_ray_verl_auto_delete_bucket]
    { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"; } && \
      _aihc_require_env "verl-rl-autopilot" && {
      gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" --quiet || {
        echo "First deletion attempt failed. Retrying in 5 seconds..."
        sleep 5
        gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID:-$(gcloud config get project)}" --quiet
      }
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
  { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"; } && \
    _aihc_require_env "verl-rl-autopilot" && {
    if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      POD_RANGE="$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --format="value(ipAllocationPolicy.clusterSecondaryRangeName)" 2>/dev/null || true)"
      if [ -n "${POD_RANGE}" ]; then
        export HASH="${POD_RANGE##*-}"
        echo "Saved cluster hash for ANP network cleanup: ${HASH}"
      fi
      gcloud container clusters delete "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          echo "Cluster ${CLUSTER_NAME} not found; skipping."
          ;;
        *)
          printf 'Error checking cluster %s:\n%s\n' "${CLUSTER_NAME}" "${_desc_err}" >&2
          false
          ;;
      esac
    fi
  }
  # [END hypercomputer_gpu_train_ray_verl_auto_delete_cluster]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

# Run network cleanup after GKE cluster is deleted (so subnets are not in use)
if [ -f "${SCRIPT_DIR}/cleanup_networks.sh" ]; then
  # [START hypercomputer_gpu_train_ray_verl_auto_delete_networks]
  { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"; } && \
    _aihc_require_env "verl-rl-autopilot" && \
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
