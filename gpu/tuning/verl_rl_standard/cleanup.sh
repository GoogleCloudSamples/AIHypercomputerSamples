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
if [ -n "${CLUSTER_NAME:-}" ] && [ -n "${CONTROL_PLANE_REGION:-}" ] && [ -n "${PROJECT_ID:-}" ] && gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud container clusters get-credentials "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || true

  # [START hypercomputer_gpu_train_ray_verl_std_delete_ray]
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
    (
      err=0
      : "${GS_BUCKET:?Set GS_BUCKET first}"
      kubectl delete job data-prep-job -n "${NAMESPACE:-default}" --ignore-not-found=true || err=1
      envsubst '${GS_BUCKET}' < "gcsfuse-storage.yaml" | kubectl delete -n "${NAMESPACE:-default}" --timeout=30s -f - --ignore-not-found=true || err=1
      kubectl delete secret hf-secret -n "${NAMESPACE:-default}" --ignore-not-found=true || err=1
      [ -z "${KSA_NAME:-}" ] || kubectl delete serviceaccount "${KSA_NAME}" -n "${NAMESPACE:-default}" --ignore-not-found=true || err=1
      exit "${err}"
    )
    # [END hypercomputer_gpu_train_ray_verl_std_delete_gcsfuse]
    [ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1
  fi
fi

# 3. Delete GCS Bucket
echo "Deleting GCS Bucket gs://${GS_BUCKET:-}..."
if [ -n "${GS_BUCKET:-}" ] && [ -n "${PROJECT_ID:-}" ] && gcloud storage buckets describe "gs://${GS_BUCKET}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  # [START hypercomputer_gpu_train_ray_verl_std_delete_bucket]
  gcloud storage rm -r "gs://${GS_BUCKET:?Set GS_BUCKET first}" --project="${PROJECT_ID:?Set PROJECT_ID first}" --quiet || {
    echo "First deletion attempt failed. Retrying in 5 seconds..."
    sleep 5
    gcloud storage rm -r "gs://${GS_BUCKET}" --project="${PROJECT_ID}" --quiet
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
  gcloud container clusters delete "${CLUSTER_NAME:?Set CLUSTER_NAME first}" \
    --location="${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}" \
    --project="${PROJECT_ID:?Set PROJECT_ID first}" --quiet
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
(
  : "${PROJECT_ID:?Set PROJECT_ID first}" "${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}"
  : "${GVNIC_NETWORK_PREFIX:?Set GVNIC_NETWORK_PREFIX first}" "${RDMA_NETWORK_PREFIX:?Set RDMA_NETWORK_PREFIX first}"
  err=0

  # Delete firewall rules belonging to each target network
  for net in "${RDMA_NETWORK_PREFIX}-net" "${GVNIC_NETWORK_PREFIX}-net"; do
    if rules="$(gcloud compute firewall-rules list --filter="network~/${net}$" --format="value(name)" --project="${PROJECT_ID}")"; then
      while IFS= read -r rule; do
        [ -z "${rule}" ] || gcloud compute firewall-rules delete "${rule}" --project="${PROJECT_ID}" --quiet || err=1
      done <<< "${rules}"
    else
      err=1
    fi
  done

  # Delete GVNIC and RDMA subnets
  for sub in "${GVNIC_NETWORK_PREFIX}-sub" "${RDMA_NETWORK_PREFIX}"-sub-{0..7}; do
    if desc_err="$(gcloud compute networks subnets describe "${sub}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      gcloud compute networks subnets delete "${sub}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet || err=1
    else
      case "${desc_err}" in
        *404*|*NOT_FOUND*|*[Nn]"ot found"*|*"does not exist"*) ;;
        *) echo "${desc_err}" >&2; err=1 ;;
      esac
    fi
  done

  # Delete VPC networks with bounded retries (re-purging any late-created firewall rules)
  for net in "${RDMA_NETWORK_PREFIX}-net" "${GVNIC_NETWORK_PREFIX}-net"; do
    if desc_err="$(gcloud compute networks describe "${net}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      deleted=0
      for attempt in 1 2 3 4 5 6; do
        if rules="$(gcloud compute firewall-rules list --filter="network~/${net}$" --format="value(name)" --project="${PROJECT_ID}")"; then
          while IFS= read -r rule; do
            [ -z "${rule}" ] || gcloud compute firewall-rules delete "${rule}" --project="${PROJECT_ID}" --quiet || true
          done <<< "${rules}"
        fi
        if gcloud compute networks delete "${net}" --project="${PROJECT_ID}" --quiet; then
          deleted=1
          break
        fi
        echo "Retrying network ${net} deletion in 10s (attempt ${attempt}/6)..."
        sleep 10
      done
      [ "${deleted}" -eq 1 ] || err=1
    else
      case "${desc_err}" in
        *404*|*NOT_FOUND*|*[Nn]"ot found"*|*"does not exist"*) ;;
        *) echo "${desc_err}" >&2; err=1 ;;
      esac
    fi
  done
  exit "${err}"
)
# [END hypercomputer_gpu_train_ray_verl_std_delete_networks]
[ $? -eq 0 ] || SCRIPT_CLEANUP_ERR=1

if [ "${SCRIPT_CLEANUP_ERR}" -ne 0 ]; then
  echo "=== Cleanup finished with errors; review messages above ===" >&2
  exit 1
fi
echo "=== Cleanup Complete ==="
