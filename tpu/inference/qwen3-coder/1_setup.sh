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

# [START hypercomputer_tpu_infer_qwen3_coder_create_cluster]
gcloud container clusters create "${CLUSTER_NAME}" \
  --project="${PROJECT_ID}" \
  --location="${REGION}" \
  --machine-type=e2-standard-4
# [END hypercomputer_tpu_infer_qwen3_coder_create_cluster]

if [ "${TPU_TYPE}" == "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_workload_policy]
gcloud compute resource-policies create workload-policy tpu7x-2x2x2-workload-policy \
    --type=HIGH_THROUGHPUT \
    --accelerator-topology=2x2x2 \
    --project="${PROJECT_ID}" \
    --region="${REGION}"
# [END hypercomputer_tpu_infer_qwen3_coder_create_workload_policy]

if [ "${USE_FLEX_START:-false}" == "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_flex_start]
gcloud container node-pools create tpu7x-pool-0 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=tpu7x-standard-4t \
    --placement-policy=tpu7x-2x2x2-workload-policy \
    --project="${PROJECT_ID}" \
    --reservation-affinity=none \
    --enable-autoscaling \
    --num-nodes=0 \
    --min-nodes=0 \
    --max-nodes=2 \
    --flex-start

gcloud container node-pools create tpu7x-pool-1 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=tpu7x-standard-4t \
    --placement-policy=tpu7x-2x2x2-workload-policy \
    --project="${PROJECT_ID}" \
    --reservation-affinity=none \
    --enable-autoscaling \
    --num-nodes=0 \
    --min-nodes=0 \
    --max-nodes=2 \
    --flex-start
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_flex_start]
elif [ "${USE_SPOT:-false}" == "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_spot]
gcloud container node-pools create tpu7x-pool-0 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=tpu7x-standard-4t \
    --num-nodes=2 \
    --placement-policy=tpu7x-2x2x2-workload-policy \
    --project="${PROJECT_ID}" \
    --spot

gcloud container node-pools create tpu7x-pool-1 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=tpu7x-standard-4t \
    --num-nodes=2 \
    --placement-policy=tpu7x-2x2x2-workload-policy \
    --project="${PROJECT_ID}" \
    --spot
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_spot]
else
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools]
gcloud container node-pools create tpu7x-pool-0 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=tpu7x-standard-4t \
    --num-nodes=2 \
    --placement-policy=tpu7x-2x2x2-workload-policy \
    --reservation-affinity=specific \
    --reservation="${RESERVATION}" \
    --project="${PROJECT_ID}"

gcloud container node-pools create tpu7x-pool-1 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=tpu7x-standard-4t \
    --num-nodes=2 \
    --placement-policy=tpu7x-2x2x2-workload-policy \
    --reservation-affinity=specific \
    --reservation="${RESERVATION}" \
    --project="${PROJECT_ID}"
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools]
fi
elif [ "${TPU_TYPE}" == "v6e" ]; then
if [ "${USE_FLEX_START:-false}" == "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_flex_start]
gcloud container node-pools create tpu-v6e-pool-0 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=ct6e-standard-4t \
    --tpu-topology=2x4 \
    --project="${PROJECT_ID}" \
    --reservation-affinity=none \
    --enable-autoscaling \
    --num-nodes=0 \
    --min-nodes=0 \
    --max-nodes=2 \
    --flex-start

gcloud container node-pools create tpu-v6e-pool-1 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=ct6e-standard-4t \
    --tpu-topology=2x4 \
    --project="${PROJECT_ID}" \
    --reservation-affinity=none \
    --enable-autoscaling \
    --num-nodes=0 \
    --min-nodes=0 \
    --max-nodes=2 \
    --flex-start
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_flex_start]
elif [ "${USE_SPOT:-false}" == "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_spot]
gcloud container node-pools create tpu-v6e-pool-0 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=ct6e-standard-4t \
    --tpu-topology=2x4 \
    --num-nodes=2 \
    --project="${PROJECT_ID}" \
    --spot

gcloud container node-pools create tpu-v6e-pool-1 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=ct6e-standard-4t \
    --tpu-topology=2x4 \
    --num-nodes=2 \
    --project="${PROJECT_ID}" \
    --spot
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_spot]
else
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e]
gcloud container node-pools create tpu-v6e-pool-0 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=ct6e-standard-4t \
    --tpu-topology=2x4 \
    --num-nodes=2 \
    --reservation-affinity=specific \
    --reservation="${RESERVATION}" \
    --project="${PROJECT_ID}"

gcloud container node-pools create tpu-v6e-pool-1 \
    --cluster="${CLUSTER_NAME}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --machine-type=ct6e-standard-4t \
    --tpu-topology=2x4 \
    --num-nodes=2 \
    --reservation-affinity=specific \
    --reservation="${RESERVATION}" \
    --project="${PROJECT_ID}"
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e]
fi
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}"
  exit 1
fi

# [START hypercomputer_tpu_infer_qwen3_coder_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}"
# [END hypercomputer_tpu_infer_qwen3_coder_get_creds]

# [START hypercomputer_tpu_infer_qwen3_coder_create_secret]
kubectl create secret generic hf-secret \
    --from-literal=hf_api_token="${HF_TOKEN}"
# [END hypercomputer_tpu_infer_qwen3_coder_create_secret]

# [START hypercomputer_tpu_infer_qwen3_coder_install_lws]
kubectl apply --server-side -k github.com/kubernetes-sigs/lws/config/default?ref=main
echo "Waiting for LWS controller to be ready..."
kubectl wait --for=condition=Available --timeout=300s deployment/lws-controller-manager -n lws-system
# [END hypercomputer_tpu_infer_qwen3_coder_install_lws]

# Wait for the LWS admission webhook Service to have ready endpoints before creating LeaderWorkerSet (LWS) objects
echo "Waiting for LWS webhook endpoints to be ready..."
for attempt in $(seq 1 30); do
  if [ -n "$(kubectl get endpoints lws-webhook-service -n lws-system \
      -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)" ]; then
    echo "LWS webhook endpoints are ready."
    break
  fi
  if [ "${attempt}" -eq 30 ]; then
    echo "Timed out waiting for LWS webhook endpoints."
    exit 1
  fi
  sleep 10
done
