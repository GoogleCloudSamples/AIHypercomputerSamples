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

echo "[$(date)] ==================== Deleting Kubernetes workloads, secret, and router... ===================="
if gcloud container clusters get-credentials "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then

  # [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_deploy_cleanup]
  kubectl delete job "${RUN_NAME}-bench" -n "${NAMESPACE}" --ignore-not-found
  kubectl delete lws "${RUN_NAME}-prefill" "${RUN_NAME}-decode" -n "${NAMESPACE}" --ignore-not-found
  kubectl wait --for=delete pvc -l run="${RUN_NAME}" -n "${NAMESPACE}" --timeout=120s || true
  kubectl delete sc "${RUN_NAME}-hyperdisk-balanced" --ignore-not-found
  kubectl delete secret "${RUN_NAME}-hf-secret" -n "${NAMESPACE}" --ignore-not-found
  helm uninstall "${RUN_NAME}" -n "${NAMESPACE}" || true
  kubectl delete namespace "${NAMESPACE}" --ignore-not-found
  # [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_deploy_cleanup]
else
  echo "Cluster ${CLUSTER_NAME} not found; skipping Kubernetes cleanup."
fi

echo "[$(date)] ==================== Deleting TPU node pools and GKE cluster... ===================="
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_cluster_cleanup]
for i in 0 1; do
  gcloud container node-pools delete "np-${i}" \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet || true
done

# [START_EXCLUDE silent]
# Wait for GKE operations to finish after node pool deletion to avoid delete conflicts
echo "Waiting for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
for attempt in $(seq 1 80); do
  if ! active_ops=$(gcloud container operations list \
      --project="${PROJECT_ID}" \
      --location="${REGION}" \
      --filter="status!=DONE AND targetLink~\"(^|/)${CLUSTER_NAME}(/|$)\"" \
      --format="value(name)" 2>/dev/null); then
    echo "  Warning: failed to list GKE operations (attempt ${attempt}/80), retrying in 15s..."
    sleep 15
    continue
  fi
  if [[ -z "${active_ops}" ]]; then
    echo "No active GKE operations on ${CLUSTER_NAME}."
    break
  fi
  echo "  Active operation(s): ${active_ops//$'\n'/, } (attempt ${attempt}/80), waiting 15s..."
  sleep 15
done
# [END_EXCLUDE]

gcloud container clusters delete "${CLUSTER_NAME}" \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --quiet || true
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_cluster_cleanup]

# Retry if the delete hit an operation that started after the wait above
for attempt in 1 2 3; do
  gcloud container clusters describe "${CLUSTER_NAME}" \
    --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || break
  echo "Cluster ${CLUSTER_NAME} still exists; retrying delete in 60s (attempt ${attempt}/3)..."
  sleep 60
  gcloud container clusters delete "${CLUSTER_NAME}" \
    --location="${REGION}" --project="${PROJECT_ID}" --quiet || true
done

echo "[$(date)] ==================== Cleanup complete. ===================="
