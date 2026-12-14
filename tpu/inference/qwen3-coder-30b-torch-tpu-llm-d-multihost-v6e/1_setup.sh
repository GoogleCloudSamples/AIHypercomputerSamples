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

# Install Helm
if ! command -v helm >/dev/null 2>&1; then
  echo "[$(date)] ==================== Installing helm... ===================="
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

echo "[$(date)] ==================== Creating GKE Standard cluster ${CLUSTER_NAME}... ===================="
if ! gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  # [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_cluster_create]
  gcloud container clusters create "${CLUSTER_NAME}" \
    --project="${PROJECT_ID}" \
    --location="${REGION}" \
    --machine-type=e2-standard-4
  # [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_cluster_create]
else
  echo "Cluster ${CLUSTER_NAME} already exists."
fi

echo "Verifying cluster status..."
STATUS=$(gcloud container clusters describe "${CLUSTER_NAME}" \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --format="value(status)")
if [[ "${STATUS}" == "RUNNING" ]]; then
  echo "[$(date)] Cluster ${CLUSTER_NAME} is RUNNING and ready for node pool creation."
else
  echo "[$(date)] Error: Cluster is in '${STATUS}' state." >&2
  exit 1
fi

echo "[$(date)] ==================== Creating two TPU v6e 2x4 node pools (Reservation: ${RESERVATION_NAME})... ===================="
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_nodepool_create]
for i in 0 1; do
  if ! gcloud container node-pools describe "np-${i}" --cluster="${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    gcloud container node-pools create "np-${i}" \
      --cluster="${CLUSTER_NAME}" \
      --project="${PROJECT_ID}" \
      --location="${REGION}" \
      --node-locations="${ZONE}" \
      --machine-type="${MACHINE_TYPE}" \
      --tpu-topology=2x4 \
      --num-nodes=2 \
      --reservation-affinity=specific \
      --reservation="${RESERVATION_NAME}"
  fi
done
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_nodepool_create]

echo "[$(date)] ==================== Getting cluster credentials... ===================="
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_cluster_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME}" \
  --location="${REGION}" \
  --project="${PROJECT_ID}"
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_cluster_get_creds]

echo "[$(date)] ==================== Installing LeaderWorkerSet... ===================="
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_lws_install]
kubectl apply --server-side -f \
  https://github.com/kubernetes-sigs/lws/releases/download/v0.8.0/manifests.yaml
kubectl wait --for=condition=Available deployment/lws-controller-manager -n lws-system --timeout=120s
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_lws_install]

# Wait for Konnectivity and async webhook CA bundles to avoid connection-refused or x509 errors when applying LWS resources
echo "Waiting for Konnectivity agent and LWS webhooks to be ready..."
kubectl wait --for=condition=Available --timeout=300s \
  deployment/konnectivity-agent -n kube-system
kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s \
  validatingwebhookconfiguration/lws-validating-webhook-configuration
kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s \
  mutatingwebhookconfiguration/lws-mutating-webhook-configuration

# Wait until all four TPU v6e nodes (two per 2x4 slice) exist
echo "Waiting for 4 TPU v6e nodes to register..."
LIMIT=180
count=0
until [[ "$(kubectl get nodes -l cloud.google.com/gke-tpu-accelerator=tpu-v6e-slice --no-headers 2>/dev/null | wc -l)" -ge 4 ]]; do
  if [[ "${count}" -ge "${LIMIT}" ]]; then
    echo "Timeout waiting for 4 TPU v6e nodes to register." >&2
    kubectl get nodes -o wide >&2 || true
    exit 1
  fi
  sleep 10
  count=$((count + 1))
done
kubectl wait --for=condition=Ready --timeout=1800s node \
  -l cloud.google.com/gke-tpu-accelerator=tpu-v6e-slice

echo "[$(date)] ==================== Setup complete ===================="
