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

# [START hypercomputer_tpu_infer_qwen3_5_397b_nodepool_create_flex_start]
gcloud container node-pools create "${NODE_POOL_NAME}" \
    --cluster="${CLUSTER_NAME}" \
    --machine-type="${MACHINE_TYPE}" \
    --location="${REGION}" \
    --node-locations="${ZONE}" \
    --project="${PROJECT_ID}" \
    --num-nodes=0 \
    --enable-autoscaling \
    --min-nodes=0 \
    --max-nodes=1 \
    --reservation-affinity=none \
    --flex-start
# [END hypercomputer_tpu_infer_qwen3_5_397b_nodepool_create_flex_start]

# [START hypercomputer_tpu_infer_qwen3_5_397b_server_logs]
kubectl wait --for=jsonpath='{.status.phase}'=Running pod -l app=vllm-qwen3-5 --timeout=1800s
kubectl logs deployment/vllm-qwen3-5 -c vllm-tpu -f
# [END hypercomputer_tpu_infer_qwen3_5_397b_server_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_server_logs_v6]
kubectl wait --for=condition=Ready pod -l app=vllm-qwen3 --timeout=1800s
kubectl logs deployment/vllm-qwen3 -c vllm-tpu -f
# [END hypercomputer_tpu_infer_qwen3_5_397b_server_logs_v6]

# [START hypercomputer_tpu_infer_qwen3_5_397b_port_forward]
kubectl port-forward service/vllm-qwen3-5-service 8000:8000
# [END hypercomputer_tpu_infer_qwen3_5_397b_port_forward]

# [START hypercomputer_tpu_infer_qwen3_5_397b_port_forward_v6]
kubectl port-forward service/vllm-qwen3-service 8000:8000
# [END hypercomputer_tpu_infer_qwen3_5_397b_port_forward_v6]

# [START hypercomputer_tpu_infer_qwen3_5_397b_benchmark_logs]
kubectl wait --for=jsonpath='{.status.phase}'=Running pod --field-selector=metadata.name=qwen3-5-bench-8k1k --timeout=600s
kubectl logs -f qwen3-5-bench-8k1k
# [END hypercomputer_tpu_infer_qwen3_5_397b_benchmark_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_benchmark_logs_v6]
kubectl wait --for=jsonpath='{.status.phase}'=Running pod/qwen3-bench-8k1k --timeout=600s
kubectl logs -f qwen3-bench-8k1k
# [END hypercomputer_tpu_infer_qwen3_5_397b_benchmark_logs_v6]

# [START hypercomputer_tpu_infer_qwen3_5_397b_auth]
gcloud auth login
gcloud auth application-default login
# [END hypercomputer_tpu_infer_qwen3_5_397b_auth]

# [START hypercomputer_tpu_infer_qwen3_5_397b_vpc_create]
gcloud compute networks create "${NETWORK}" \
  --project="${PROJECT_ID}" \
  --subnet-mode=custom \
  --mtu=8896 \
  --bgp-routing-mode=regional

gcloud compute networks subnets create "${SUBNETWORK}" \
  --project="${PROJECT_ID}" \
  --network="${NETWORK}" \
  --region="${REGION}" \
  --range="192.168.0.0/18" \
  --secondary-range="pods=10.4.0.0/14,services=10.0.32.0/20" \
  --enable-private-ip-google-access

gcloud compute firewall-rules create "${NETWORK}-allow-internal" \
  --project="${PROJECT_ID}" \
  --network="${NETWORK}" \
  --action=ALLOW \
  --direction=INGRESS \
  --rules=tcp:0-65535,udp:0-65535,icmp \
  --source-ranges="192.168.0.0/16,10.4.0.0/14,10.0.32.0/20"
# [END hypercomputer_tpu_infer_qwen3_5_397b_vpc_create]

# [START hypercomputer_tpu_infer_qwen3_5_397b_fetch_server_manifest]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-5-397b/qwen3_5_server.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_fetch_server_manifest]

# [START hypercomputer_tpu_infer_qwen3_5_397b_fetch_server_manifest_v6]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-5-397b/qwen3_server.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_fetch_server_manifest_v6]

# [START hypercomputer_tpu_infer_qwen3_5_397b_fetch_benchmark_manifest]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-5-397b/qwen3_5-benchmark-8k1k.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_fetch_benchmark_manifest]

# [START hypercomputer_tpu_infer_qwen3_5_397b_fetch_benchmark_manifest_v6]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-5-397b/qwen3-benchmark-8k1k.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_fetch_benchmark_manifest_v6]
