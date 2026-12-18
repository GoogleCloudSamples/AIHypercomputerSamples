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

TPU_TYPE="${TPU_TYPE:-v7x}"

if [[ "${TPU_TYPE}" == "v6e" ]]; then
  MACHINE_TYPE="${MACHINE_TYPE:-ct6e-standard-4t}"
  TOPOLOGY="${TOPOLOGY:-2x4}"
else
  MACHINE_TYPE="${MACHINE_TYPE:-tpu7x-standard-4t}"
  TOPOLOGY="${TOPOLOGY:-2x2x2}"
  WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-policy}"
fi

if [ "${USE_FLEX_START:-false}" != "true" ] && [ "${USE_SPOT:-false}" != "true" ] && \
   [ -n "${RESERVATION_NAME:-}" ] && [[ "${RESERVATION_NAME}" != YOUR_* && "${RESERVATION_NAME}" != "spot" && "${RESERVATION_NAME}" != "none" && "${RESERVATION_NAME}" != */* ]]; then
  gcloud compute reservations describe "${RESERVATION_NAME}" --zone="${ZONE}" --project="${PROJECT_ID}" >/dev/null
fi

echo "[$(date)] ==================== Creating GKE Standard cluster ${CLUSTER_NAME}... ===================="
if ! gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_create]
  gcloud container clusters create "${CLUSTER_NAME}" \
      --project="${PROJECT_ID}" \
      --location="${REGION}" \
      --machine-type="e2-standard-4" \
      --workload-pool="${PROJECT_ID}.svc.id.goog"
  # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_create]
else
  echo "Cluster ${CLUSTER_NAME} already exists."
fi

echo "Verifying cluster status..."
STATUS=$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --format="value(status)")

if [[ "${STATUS}" == "RUNNING" ]]; then
  echo "[$(date)] Cluster ${CLUSTER_NAME} is RUNNING and ready for node pool creation."
else
  echo "[$(date)] Warning: Cluster is in '${STATUS}' state." >&2
  exit 1
fi

if [[ "${TPU_TYPE}" == "v7x" ]]; then
  echo "[$(date)] ==================== Creating workload policy ${WORKLOAD_POLICY_NAME}... ===================="
  if ! gcloud compute resource-policies describe "${WORKLOAD_POLICY_NAME}" --region="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_workload_policy_create]
    gcloud compute resource-policies create workload-policy "${WORKLOAD_POLICY_NAME}" \
        --type=HIGH_THROUGHPUT \
        --accelerator-topology=2x2x2 \
        --project="${PROJECT_ID}" \
        --region="${REGION}"
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_workload_policy_create]
  else
    echo "Workload policy ${WORKLOAD_POLICY_NAME} already exists."
  fi
fi

if [[ "${TPU_TYPE}" == "v7x" ]]; then
  if [[ "${USE_SPOT:-false}" != "true" && -n "${RESERVATION_NAME:-}" && "${RESERVATION_NAME}" != "YOUR_RESERVATION_NAME" && "${RESERVATION_NAME}" != "spot" && "${RESERVATION_NAME}" != "none" ]]; then
    echo "[$(date)] ==================== Creating TPU v7x node pools np-0 and np-1 (Reservation: ${RESERVATION_NAME})... ===================="
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_reservation]
    for NODE_POOL_NAME in np-0 np-1; do
      if ! gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster="${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
        gcloud container node-pools create "${NODE_POOL_NAME}" \
            --cluster="${CLUSTER_NAME}" \
            --machine-type="${MACHINE_TYPE}" \
            --placement-policy="${WORKLOAD_POLICY_NAME}" \
            --location="${REGION}" \
            --node-locations="${ZONE}" \
            --project="${PROJECT_ID}" \
            --num-nodes=2 \
            --reservation-affinity=specific \
            --reservation="${RESERVATION_NAME}"
      fi
    done
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_reservation]
  else
    echo "[$(date)] ==================== Creating TPU v7x node pools np-0 and np-1 (Spot VMs)... ===================="
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_spot]
    for NODE_POOL_NAME in np-0 np-1; do
      if ! gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster="${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
        gcloud container node-pools create "${NODE_POOL_NAME}" \
            --cluster="${CLUSTER_NAME}" \
            --machine-type="${MACHINE_TYPE}" \
            --placement-policy="${WORKLOAD_POLICY_NAME}" \
            --location="${REGION}" \
            --node-locations="${ZONE}" \
            --project="${PROJECT_ID}" \
            --num-nodes=2 \
            --spot
      fi
    done
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_spot]
  fi
elif [[ "${TPU_TYPE}" == "v6e" ]]; then
  if [[ "${USE_SPOT:-false}" != "true" && -n "${RESERVATION_NAME:-}" && "${RESERVATION_NAME}" != "YOUR_RESERVATION_NAME" && "${RESERVATION_NAME}" != "spot" && "${RESERVATION_NAME}" != "none" ]]; then
    echo "[$(date)] ==================== Creating TPU v6e node pools np-0 and np-1 (Reservation: ${RESERVATION_NAME})... ===================="
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_reservation_v6e]
    for NODE_POOL_NAME in np-0 np-1; do
      if ! gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster="${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
        gcloud container node-pools create "${NODE_POOL_NAME}" \
            --cluster="${CLUSTER_NAME}" \
            --machine-type="${MACHINE_TYPE}" \
            --tpu-topology="${TOPOLOGY}" \
            --location="${REGION}" \
            --node-locations="${ZONE}" \
            --project="${PROJECT_ID}" \
            --num-nodes=2 \
            --reservation-affinity=specific \
            --reservation="${RESERVATION_NAME}"
      fi
    done
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_reservation_v6e]
  else
    echo "[$(date)] ==================== Creating TPU v6e node pools np-0 and np-1 (Spot VMs)... ===================="
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_spot_v6e]
    for NODE_POOL_NAME in np-0 np-1; do
      if ! gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster="${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
        gcloud container node-pools create "${NODE_POOL_NAME}" \
            --cluster="${CLUSTER_NAME}" \
            --machine-type="${MACHINE_TYPE}" \
            --tpu-topology="${TOPOLOGY}" \
            --location="${REGION}" \
            --node-locations="${ZONE}" \
            --project="${PROJECT_ID}" \
            --num-nodes=2 \
            --spot
      fi
    done
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_spot_v6e]
  fi
fi

echo "[$(date)] ==================== Getting cluster credentials... ===================="
# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}"
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_get_creds]

echo "[$(date)] ==================== Creating hf-secret secret... ===================="
# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_secret_create]
kubectl create secret generic hf-secret \
    --from-literal=hf_api_token="${HF_TOKEN:?}" \
    --dry-run=client -o yaml | kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_secret_create]

echo "[$(date)] ==================== Installing JobSet CRD... ===================="
# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_jobset_install]
kubectl apply --server-side -f https://github.com/kubernetes-sigs/jobset/releases/download/v0.12.0/manifests.yaml
kubectl wait --for=condition=Available --timeout=300s deployment/jobset-controller-manager -n jobset-system
kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s validatingwebhookconfiguration/jobset-validating-webhook-configuration
kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s mutatingwebhookconfiguration/jobset-mutating-webhook-configuration
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_jobset_install]
