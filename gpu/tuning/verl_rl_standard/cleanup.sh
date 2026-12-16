#!/bin/bash
#
# Copyright 2026 Google LLC. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -uo pipefail
SCRIPT_CLEANUP_ERR=0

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

if [ "${AIHC_SKIP_ENV_VALIDATE:-0}" != "1" ]; then
  if ! _aihc_require_env "verl-rl-standard"; then
    exit 1
  fi
  for _var in PROJECT_ID CONTROL_PLANE_REGION CLUSTER_NAME GS_BUCKET GVNIC_NETWORK_PREFIX RDMA_NETWORK_PREFIX; do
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

# 1. Delete Ray Cluster & Force remove finalizers if stuck
echo "Deleting Ray Cluster (if exists)..."
if [ -n "${CLUSTER_NAME:-}" ] && [ -n "${CONTROL_PLANE_REGION:-}" ] && [ -n "${PROJECT_ID:-}" ] && gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud container clusters get-credentials "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || true

  # [START hypercomputer_gpu_train_ray_verl_std_delete_ray]
  { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-standard.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-standard.env"; } && \
    _aihc_require_env "verl-rl-standard" && \
    kubectl delete raycluster b200-ray-cluster -n "${NAMESPACE:-default}" --timeout=30s --ignore-not-found=true
  # [END hypercomputer_gpu_train_ray_verl_std_delete_ray]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

  # Force remove finalizers on any remaining rayclusters to prevent hanging GKE deletion
  kubectl get raycluster -n "${NAMESPACE:-default}" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | xargs -r -I {} kubectl patch raycluster {} -n "${NAMESPACE:-default}" -p '{"metadata":{"finalizers":null}}' --type=merge || true
fi

# 2. Delete GCS FUSE Storage, data-prep Job, Secret, and Service Account
echo "Deleting GCS FUSE Storage..."
if [ -f "gcsfuse-storage.yaml" ]; then
  if [ -n "${CLUSTER_NAME:-}" ] && [ -n "${CONTROL_PLANE_REGION:-}" ] && [ -n "${PROJECT_ID:-}" ] && gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    # [START hypercomputer_gpu_train_ray_verl_std_delete_gcsfuse]
    { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-standard.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-standard.env"; } && \
      _aihc_require_env "verl-rl-standard" && {
      _cleanup_err=0
      kubectl delete job data-prep-job -n "${NAMESPACE:-default}" --ignore-not-found=true || _cleanup_err=1
      envsubst '${GS_BUCKET}' < "gcsfuse-storage.yaml" | kubectl delete -n "${NAMESPACE:-default}" --timeout=30s -f - --ignore-not-found=true || _cleanup_err=1
      kubectl delete secret hf-secret -n "${NAMESPACE:-default}" --ignore-not-found=true || _cleanup_err=1
      if [ -n "${KSA_NAME:-}" ]; then
        kubectl delete serviceaccount "${KSA_NAME}" -n "${NAMESPACE:-default}" --ignore-not-found=true || _cleanup_err=1
      fi
      [ "${_cleanup_err}" -eq 0 ] || { printf 'Warning: one or more Kubernetes cleanup commands failed; inspect errors above.\n' >&2; false; }
    }
    # [END hypercomputer_gpu_train_ray_verl_std_delete_gcsfuse]
    [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
  fi
fi

# 3. Delete GCS Bucket
echo "Deleting GCS Bucket gs://${GS_BUCKET:-}..."
if [ -n "${GS_BUCKET:-}" ] && [ -n "${PROJECT_ID:-}" ] && gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  # [START hypercomputer_gpu_train_ray_verl_std_delete_bucket]
  { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-standard.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-standard.env"; } && \
    _aihc_require_env "verl-rl-standard" && {
    gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID}" --quiet || {
      echo "First deletion attempt failed. Retrying in 5 seconds..."
      sleep 5
      gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID}" --quiet
    }
  }
  # [END hypercomputer_gpu_train_ray_verl_std_delete_bucket]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

# 4. Delete GKE Cluster and Wait for This Cluster's Managed Instance Groups to vanish
echo "Deleting GKE Cluster ${CLUSTER_NAME:-}..."
CLUSTER_MIG_ENTRIES=""
if [ -n "${CLUSTER_NAME:-}" ] && [ -n "${CONTROL_PLANE_REGION:-}" ] && [ -n "${PROJECT_ID:-}" ] && gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  # Capture exact Managed Instance Group (zone, name) pairs belonging ONLY to this cluster
  # before cluster deletion, avoiding unsafe substring filters across unrelated clusters.
  CLUSTER_MIG_ENTRIES="$(gcloud container clusters describe "${CLUSTER_NAME}" \
    --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" \
    --format="value(nodePools[].instanceGroupUrls)" 2>/dev/null \
    | tr ';,' '\n' \
    | sed -n 's|.*/zones/\([^/]*\)/instanceGroupManagers/\([^/]*\).*|\1 \2|p' || true)"

  for op in $(gcloud container operations list --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --filter="status=RUNNING AND targetLink~clusters/${CLUSTER_NAME}$" --format="value(name)" 2>/dev/null); do
    echo "Waiting for active GKE operation ${op} to finish before deleting cluster..."
    gcloud container operations wait "${op}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" || true
  done
  # [START hypercomputer_gpu_train_ray_verl_std_delete_cluster]
  { [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-standard.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-standard.env"; } && \
    _aihc_require_env "verl-rl-standard" && \
    gcloud container clusters delete "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet
  # [END hypercomputer_gpu_train_ray_verl_std_delete_cluster]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

# Bounded cleanup/wait for any orphaned Managed Instance Groups captured from this cluster
if [ -n "${CLUSTER_MIG_ENTRIES}" ]; then
  echo "Checking for remaining GKE Instance Groups owned by ${CLUSTER_NAME}..."
  while read -r mig_zone mig_name; do
    [ -z "${mig_name}" ] && continue
    if gcloud compute instance-groups managed describe "${mig_name}" --zone="${mig_zone}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      echo "Force deleting orphaned instance group: ${mig_name} in zone ${mig_zone}"
      gcloud compute instance-groups managed delete "${mig_name}" --zone="${mig_zone}" --project="${PROJECT_ID}" --quiet || true
    fi
  done <<< "${CLUSTER_MIG_ENTRIES}"

  echo "Waiting for Managed Instance Groups to fully terminate (up to 600s)..."
  MIG_WAIT_DEADLINE=$((SECONDS + 600))
  while true; do
    REMAINING=0
    while read -r mig_zone mig_name; do
      [ -z "${mig_name}" ] && continue
      if gcloud compute instance-groups managed describe "${mig_name}" --zone="${mig_zone}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
        REMAINING=1
        break
      fi
    done <<< "${CLUSTER_MIG_ENTRIES}"
    if [ "${REMAINING}" -eq 0 ]; then
      break
    fi
    if [ "${SECONDS}" -ge "${MIG_WAIT_DEADLINE}" ]; then
      echo "Warning: Timed out after 600s waiting for Managed Instance Groups to terminate; continuing to network cleanup." >&2
      break
    fi
    echo "Instance groups still terminating in GCP, waiting 10s..."
    sleep 10
  done
fi

# 5. Delete VPC Networks and Subnets
echo "Deleting VPC Networks and Subnets..."

# [START hypercomputer_gpu_train_ray_verl_std_delete_networks]
{ [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/verl-rl-standard.env" ] || . "${HOME}/.config/aihypercomputer/verl-rl-standard.env"; } && \
  _aihc_require_env "verl-rl-standard" && {
  _net_cleanup_err=0
  # Safely delete firewall rules belonging ONLY to the exact target network
  delete_network_firewalls() {
    local net_name="$1"
    echo "Deleting firewall rules associated with network ${net_name}..."
    for rule in $(gcloud compute firewall-rules list --filter="network~/${net_name}$" --format="value(name)" --project="${PROJECT_ID}" 2>/dev/null); do
      echo "Deleting firewall rule ${rule}..."
      gcloud compute firewall-rules delete "${rule}" --project="${PROJECT_ID}" --quiet || _net_cleanup_err=1
    done
  }

  # Delete firewalls for both networks
  delete_network_firewalls "${RDMA_NETWORK_PREFIX}-net"
  delete_network_firewalls "${GVNIC_NETWORK_PREFIX}-net"

  # Delete RDMA subnets
  echo "Deleting RDMA subnets..."
  for N in $(seq 0 7); do
    if _desc_err="$(gcloud compute networks subnets describe "${RDMA_NETWORK_PREFIX}-sub-${N}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Deleting subnet ${RDMA_NETWORK_PREFIX}-sub-${N}..."
      gcloud compute networks subnets delete "${RDMA_NETWORK_PREFIX}-sub-${N}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || _net_cleanup_err=1
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
        *) printf 'Error checking subnet %s-sub-%s:\n%s\n' "${RDMA_NETWORK_PREFIX}" "${N}" "${_desc_err}" >&2; _net_cleanup_err=1 ;;
      esac
    fi
  done

  # Delete GVNIC subnet
  if _desc_err="$(gcloud compute networks subnets describe "${GVNIC_NETWORK_PREFIX}-sub" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    echo "Deleting GVNIC subnet ${GVNIC_NETWORK_PREFIX}-sub..."
    gcloud compute networks subnets delete "${GVNIC_NETWORK_PREFIX}-sub" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || _net_cleanup_err=1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
      *) printf 'Error checking subnet %s-sub:\n%s\n' "${GVNIC_NETWORK_PREFIX}" "${_desc_err}" >&2; _net_cleanup_err=1 ;;
    esac
  fi

  # Delete VPC networks with bounded retries
  delete_vpc_network_with_retry() {
    local net_name="$1" _deleted=0 _desc_err=""
    if _desc_err="$(gcloud compute networks describe "${net_name}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Deleting network ${net_name}..."
      for attempt in 1 2 3 4 5 6; do
        delete_network_firewalls "${net_name}"
        if gcloud compute networks delete "${net_name}" --project="${PROJECT_ID}" --quiet; then
          echo "Successfully deleted network ${net_name}"
          _deleted=1
          break
        fi
        echo "Failed to delete network ${net_name} on attempt ${attempt}/6. Retrying in 10s..."
        sleep 10
      done
      [ "${_deleted}" -eq 1 ] || _net_cleanup_err=1
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
        *) printf 'Error checking network %s:\n%s\n' "${net_name}" "${_desc_err}" >&2; _net_cleanup_err=1 ;;
      esac
    fi
  }

  delete_vpc_network_with_retry "${RDMA_NETWORK_PREFIX}-net"
  delete_vpc_network_with_retry "${GVNIC_NETWORK_PREFIX}-net"
  [ "${_net_cleanup_err}" -eq 0 ] || { printf 'Warning: one or more network cleanup steps failed; inspect errors above.\n' >&2; false; }
}
# [END hypercomputer_gpu_train_ray_verl_std_delete_networks]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

if [ "${SCRIPT_CLEANUP_ERR}" -ne 0 ]; then
  echo "=== Cleanup finished with errors; review messages above ===" >&2
  exit 1
fi
echo "=== Cleanup Complete ==="
