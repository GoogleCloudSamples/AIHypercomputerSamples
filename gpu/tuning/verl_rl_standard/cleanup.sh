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

for _var in PROJECT_ID CONTROL_PLANE_REGION CLUSTER_NAME GS_BUCKET GVNIC_NETWORK_PREFIX RDMA_NETWORK_PREFIX; do
  case "$(printenv "${_var}" 2>/dev/null || true)" in
    ""|YOUR_*)
      printf 'Error: %s is empty or still uses a placeholder; export your environment variables (Step 1) first.\n' "${_var}" >&2
      exit 1
      ;;
  esac
done

echo "=== Starting Cleanup ==="

# 1. Delete Ray Cluster & Force remove finalizers if stuck
echo "Deleting Ray Cluster (if exists)..."
if gcloud container clusters describe ${CLUSTER_NAME} --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} >/dev/null 2>&1; then
  gcloud container clusters get-credentials ${CLUSTER_NAME} --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} --quiet || true

  # [START hypercomputer_gpu_train_ray_verl_std_delete_ray]
  kubectl delete raycluster b200-ray-cluster -n "${NAMESPACE:-default}" --timeout=30s --ignore-not-found=true
  # [END hypercomputer_gpu_train_ray_verl_std_delete_ray]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

  # Force remove finalizers on any remaining rayclusters to prevent hanging GKE deletion
  kubectl get raycluster -n ${NAMESPACE} -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | xargs -r -I {} kubectl patch raycluster {} -n ${NAMESPACE} -p '{"metadata":{"finalizers":null}}' --type=merge || true
fi

# 2. Delete GCS FUSE Storage
echo "Deleting GCS FUSE Storage..."
if [ -f "gcsfuse-storage.yaml" ]; then
  if gcloud container clusters describe ${CLUSTER_NAME} --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} >/dev/null 2>&1; then
    # [START hypercomputer_gpu_train_ray_verl_std_delete_gcsfuse]
    kubectl delete job data-prep-job -n "${NAMESPACE:-default}" --ignore-not-found=true
    envsubst '${GS_BUCKET}' < "gcsfuse-storage.yaml" | kubectl delete -n "${NAMESPACE:-default}" --timeout=30s -f - --ignore-not-found=true
    # [END hypercomputer_gpu_train_ray_verl_std_delete_gcsfuse]
    [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
  fi
fi

# 3. Delete secrets and service accounts
echo "Deleting secrets and service accounts..."
if gcloud container clusters describe ${CLUSTER_NAME} --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} >/dev/null 2>&1; then
  kubectl delete secret hf-secret -n ${NAMESPACE} --ignore-not-found=true || true
  kubectl delete serviceaccount ${KSA_NAME} -n ${NAMESPACE} --ignore-not-found=true || true
fi

# 4. Delete GCS Bucket
echo "Deleting GCS Bucket gs://${GS_BUCKET}..."
if gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  # [START hypercomputer_gpu_train_ray_verl_std_delete_bucket]
  gcloud storage rm -r "gs://${GS_BUCKET:?Set GS_BUCKET first}" --project="${PROJECT_ID:?Set PROJECT_ID first}" --quiet || {
    echo "First deletion attempt failed. Retrying in 5 seconds..."
    sleep 5
    gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID}" --quiet
  }
  # [END hypercomputer_gpu_train_ray_verl_std_delete_bucket]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

# 5. Delete GKE Cluster and Wait for This Cluster's Managed Instance Groups to vanish
echo "Deleting GKE Cluster ${CLUSTER_NAME}..."
CLUSTER_MIG_ENTRIES=""
if gcloud container clusters describe ${CLUSTER_NAME} --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} >/dev/null 2>&1; then
  CLUSTER_MIG_ENTRIES="$(gcloud container clusters describe "${CLUSTER_NAME}" \
    --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" \
    --format="value(nodePools[].instanceGroupUrls)" 2>/dev/null \
    | tr ';,' '\n' \
    | sed -n 's|.*/zones/\([^/]*\)/instanceGroupManagers/\([^/]*\).*|\1 \2|p' || true)"

  for op in $(gcloud container operations list --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} --filter="status=RUNNING AND targetLink~clusters/${CLUSTER_NAME}$" --format="value(name)" 2>/dev/null); do
    echo "Waiting for active GKE operation ${op} to finish before deleting cluster..."
    gcloud container operations wait "${op}" --location=${CONTROL_PLANE_REGION} --project=${PROJECT_ID} || true
  done
  # [START hypercomputer_gpu_train_ray_verl_std_delete_cluster]
  gcloud container clusters delete "${CLUSTER_NAME:?Set CLUSTER_NAME first}" \
    --location="${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}" \
    --project="${PROJECT_ID:?Set PROJECT_ID first}" --quiet
  # [END hypercomputer_gpu_train_ray_verl_std_delete_cluster]
  [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
fi

# Bounded cleanup/wait for any orphaned Managed Instance Groups owned by this cluster
if [ -n "${CLUSTER_MIG_ENTRIES}" ]; then
  echo "Checking for remaining GKE Instance Groups owned by ${CLUSTER_NAME}..."
  while read -r mig_zone mig_name; do
    [ -z "${mig_name}" ] && continue
    if gcloud compute instance-groups managed describe "${mig_name}" --zone="${mig_zone}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      echo "Force deleting orphaned instance group: ${mig_name} in zone ${mig_zone}"
      gcloud compute instance-groups managed delete "${mig_name}" --zone="${mig_zone}" --project="${PROJECT_ID}" --quiet || true
    fi
  done <<< "${CLUSTER_MIG_ENTRIES}"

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
    [ "${REMAINING}" -eq 0 ] && break
    if [ "${SECONDS}" -ge "${MIG_WAIT_DEADLINE}" ]; then
      echo "Warning: Timed out after 600s waiting for Managed Instance Groups to terminate." >&2
      break
    fi
    echo "Instance groups still terminating in GCP, waiting 10s..."
    sleep 10
  done
fi

# 6. Delete VPC Networks and Subnets
echo "Deleting VPC Networks and Subnets..."

# [START hypercomputer_gpu_train_ray_verl_std_delete_networks]
: "${PROJECT_ID:?Set PROJECT_ID first}" "${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}" "${GVNIC_NETWORK_PREFIX:?Set GVNIC_NETWORK_PREFIX first}" "${RDMA_NETWORK_PREFIX:?Set RDMA_NETWORK_PREFIX first}"
# Function to safely delete all firewall rules for a given network
delete_network_firewalls() {
  local NET_NAME=$1
  local rules rule fw_err=0
  echo "Deleting all firewall rules associated with network ${NET_NAME}..."
  if ! rules="$(gcloud compute firewall-rules list --filter="network~/${NET_NAME}$" --format="value(name)" --project="${PROJECT_ID}")"; then
    return 1
  fi
  while IFS= read -r rule; do
    [ -z "${rule}" ] && continue
    echo "Deleting firewall rule ${rule}..."
    gcloud compute firewall-rules delete "${rule}" --project="${PROJECT_ID}" --quiet || fw_err=1
  done <<< "${rules}"
  return "${fw_err}"
}

NET_CLEANUP_ERR=0

# Delete Firewalls for both networks
delete_network_firewalls "${RDMA_NETWORK_PREFIX}-net" || NET_CLEANUP_ERR=1
delete_network_firewalls "${GVNIC_NETWORK_PREFIX}-net" || NET_CLEANUP_ERR=1

# Delete RDMA subnets
echo "Deleting RDMA subnets..."
for N in $(seq 0 7); do
  if gcloud compute networks subnets describe "${RDMA_NETWORK_PREFIX}-sub-${N}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    echo "Deleting subnet ${RDMA_NETWORK_PREFIX}-sub-${N}..."
    gcloud compute networks subnets delete "${RDMA_NETWORK_PREFIX}-sub-${N}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || NET_CLEANUP_ERR=1
  fi
done

# Delete GVNIC subnet
if gcloud compute networks subnets describe "${GVNIC_NETWORK_PREFIX}-sub" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Deleting GVNIC subnet ${GVNIC_NETWORK_PREFIX}-sub..."
  gcloud compute networks subnets delete "${GVNIC_NETWORK_PREFIX}-sub" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || NET_CLEANUP_ERR=1
fi

# Function to delete VPC Network with retry and firewall re-purge
delete_vpc_network_with_retry() {
  local NET_NAME=$1
  if gcloud compute networks describe "${NET_NAME}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    echo "Deleting network ${NET_NAME}..."
    for attempt in 1 2 3 4 5 6; do
      delete_network_firewalls "${NET_NAME}" || true
      if gcloud compute networks delete "${NET_NAME}" --project="${PROJECT_ID}" --quiet; then
        echo "Successfully deleted network ${NET_NAME}"
        return 0
      fi
      echo "Failed to delete network ${NET_NAME} on attempt ${attempt}. Retrying in 10s..."
      sleep 10
    done
    return 1
  fi
}

# Delete Networks safely with retry
delete_vpc_network_with_retry "${RDMA_NETWORK_PREFIX}-net" || NET_CLEANUP_ERR=1
delete_vpc_network_with_retry "${GVNIC_NETWORK_PREFIX}-net" || NET_CLEANUP_ERR=1
[ "${NET_CLEANUP_ERR}" -eq 0 ]
# [END hypercomputer_gpu_train_ray_verl_std_delete_networks]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

if [ "${SCRIPT_CLEANUP_ERR}" -ne 0 ]; then
  echo "=== Cleanup finished with errors; review messages above ===" >&2
  exit 1
fi
echo "=== Cleanup Complete ==="
