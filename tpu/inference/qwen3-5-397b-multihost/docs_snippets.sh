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

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_count_shards]
gcloud storage ls "gs://${GCS_BUCKET}/Qwen/Qwen3.5-397B-A17B-FP8/*.safetensors" | wc -l
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_count_shards]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_deploy]
envsubst '${GCS_BUCKET} ${VLLM_IMAGE}' < "v7x_qwen3_5_server_multihost_slice.yaml" | kubectl apply -f -
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_deploy]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_download_logs]
kubectl wait --for=condition=Ready pod -l job-name=download-qwen35 --timeout=600s
kubectl logs -f job/download-qwen35
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_download_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_wait_ready]
kubectl wait --for=condition=Ready --timeout=1800s pod -l jobset.sigs.k8s.io/jobset-name=vllm-qwen3-5-397b-pd-disagg-v7x
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_wait_ready]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_server_logs]
kubectl logs -l jobset.sigs.k8s.io/replicatedjob-name=prefill -f --tail=-1 --prefix=true
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_server_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_decode_logs]
kubectl logs -l jobset.sigs.k8s.io/replicatedjob-name=decode -f --tail=-1 --prefix=true
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_decode_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_benchmark_logs]
kubectl wait --for=condition=Ready pod -l job-name=vllm-qwen3-5-397b-pd-disagg-v7x-tester --timeout=300s
kubectl logs -f job/vllm-qwen3-5-397b-pd-disagg-v7x-tester
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_benchmark_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_curl_download_job_yaml]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/tpu/inference/qwen3-5-397b-multihost/download_model.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_curl_download_job_yaml]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_curl_server_yaml]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/tpu/inference/qwen3-5-397b-multihost/v7x_qwen3_5_server_multihost_slice.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_curl_server_yaml]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_curl_benchmark_yaml]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/tpu/inference/qwen3-5-397b-multihost/v7x_qwen3_5_benchmark_multihost_slice.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_curl_benchmark_yaml]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_flex_start]
for NODE_POOL_NAME in np-0 np-1; do
  gcloud container node-pools create "${NODE_POOL_NAME}" \
      --cluster="${CLUSTER_NAME}" \
      --machine-type="${MACHINE_TYPE}" \
      --placement-policy="${WORKLOAD_POLICY_NAME}" \
      --location="${REGION}" \
      --node-locations="${ZONE}" \
      --project="${PROJECT_ID}" \
      --reservation-affinity=none \
      --enable-autoscaling \
      --num-nodes=0 \
      --min-nodes=0 \
      --max-nodes=2 \
      --flex-start
done
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_create_flex_start]
# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_count_shards]
gcloud storage ls "gs://${GCS_BUCKET}/Qwen/Qwen3-30B-A3B-FP8/*.safetensors" | wc -l
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_count_shards]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_deploy]
envsubst '${GCS_BUCKET} ${VLLM_IMAGE}' < "v6e_qwen3_server_multihost_slice.yaml" | kubectl apply -f -
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_deploy]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_download_logs]
kubectl wait --for=condition=Ready pod -l job-name=download-qwen3 --timeout=600s
kubectl logs -f job/download-qwen3
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_download_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_wait_ready]
kubectl wait --for=condition=Ready --timeout=1800s pod -l jobset.sigs.k8s.io/jobset-name=vllm-qwen3-30b-pd-disagg-v6e
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_wait_ready]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_server_logs]
kubectl logs -l jobset.sigs.k8s.io/replicatedjob-name=prefill -f --tail=-1 --prefix=true
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_server_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_decode_logs]
kubectl logs -l jobset.sigs.k8s.io/replicatedjob-name=decode -f --tail=-1 --prefix=true
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_decode_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_benchmark_logs]
kubectl wait --for=condition=Ready pod -l job-name=vllm-qwen3-30b-pd-disagg-v6e-tester --timeout=300s
kubectl logs -f job/vllm-qwen3-30b-pd-disagg-v6e-tester
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_benchmark_logs]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_curl_download_job_yaml]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/tpu/inference/qwen3-5-397b-multihost/download_qwen3_30b.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_curl_download_job_yaml]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_curl_server_yaml]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/tpu/inference/qwen3-5-397b-multihost/v6e_qwen3_server_multihost_slice.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_curl_server_yaml]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_curl_benchmark_yaml]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/tpu/inference/qwen3-5-397b-multihost/v6e_qwen3_benchmark_multihost_slice.yaml
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_curl_benchmark_yaml]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_nodepool_create_spot]
for NODE_POOL_NAME in np-0 np-1; do
  gcloud container node-pools create "${NODE_POOL_NAME}" \
      --project="${PROJECT_ID}" \
      --location="${REGION}" \
      --cluster="${CLUSTER_NAME}" \
      --node-locations="${ZONE}" \
      --machine-type="${MACHINE_TYPE}" \
      --tpu-topology="${TOPOLOGY}" \
      --num-nodes=2 \
      --spot
done
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_nodepool_create_spot]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_nodepool_create_flex_start]
for NODE_POOL_NAME in np-0 np-1; do
  gcloud container node-pools create "${NODE_POOL_NAME}" \
      --project="${PROJECT_ID}" \
      --location="${REGION}" \
      --cluster="${CLUSTER_NAME}" \
      --node-locations="${ZONE}" \
      --machine-type="${MACHINE_TYPE}" \
      --tpu-topology="${TOPOLOGY}" \
      --reservation-affinity=none \
      --enable-autoscaling \
      --num-nodes=0 \
      --min-nodes=0 \
      --max-nodes=2 \
      --flex-start
done
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_nodepool_create_flex_start]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_port_forward]
kubectl port-forward job/vllm-qwen3-5-397b-pd-disagg-v7x-proxy-0 10000:10000
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_port_forward]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_test_inference]
kubectl exec job/vllm-qwen3-5-397b-pd-disagg-v7x-proxy-0 -c vllm-tpu-proxy -- \
  curl -fsS -X POST http://localhost:10000/v1/chat/completions \
    -H "Content-Type: application/json" \
    -d '{
        "model": "Qwen/Qwen3.5-397B-A17B-FP8",
        "messages": [
            {"role": "user", "content": "Hello! Tell me a short joke."}
        ],
        "chat_template_kwargs": {"enable_thinking": false},
        "max_tokens": 1024,
        "temperature": 0.7
    }'
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_test_inference]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_port_forward]
kubectl port-forward job/vllm-qwen3-30b-pd-disagg-v6e-proxy-0 10000:10000
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_port_forward]

# [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_test_inference]
(
  set -o pipefail
  kubectl exec job/vllm-qwen3-30b-pd-disagg-v6e-proxy-0 \
      -c vllm-tpu-proxy -- \
    curl -fsS --max-time 180 \
      http://localhost:10000/v1/chat/completions \
      -H "Content-Type: application/json" \
      -d '{
        "model": "Qwen/Qwen3-30B-A3B-FP8",
        "messages": [{
          "role": "user",
          "content": "What is the capital of France? City name only."
        }],
        "chat_template_kwargs": {"enable_thinking": false},
        "max_completion_tokens": 1024,
        "temperature": 0.7,
        "top_p": 0.8,
        "top_k": 20
      }' | jq -es '
        if length != 1 then error("Expected one response") else .[0] end
        | .choices[0] as $choice
        | if $choice.finish_reason == "stop" and
             ($choice.message.content | type == "string" and test("\\S"))
          then . else error(tojson) end'
)
# [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_v6e_test_inference]
