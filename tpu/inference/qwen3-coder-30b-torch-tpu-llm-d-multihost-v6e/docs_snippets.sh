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

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_auth]
gcloud auth login
gcloud auth application-default login
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_auth]

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_repo_setup]
# Clone the llm-d repo (this tutorial is tested with v1.0.0)
git clone --branch v1.0.0 https://github.com/llm-d/llm-d.git && cd llm-d

# Set env vars
export REPO_ROOT=$(pwd)
export NAMESPACE=shared-benchmarks # Namespace for llm-d benchmarks to run
export RUN_NAME=qwen3-pd-01 # Unique identifier per run in the shared namespace

# Define ROUTER_STANDALONE_CHART and ROUTER_CHART_VERSION
source "${REPO_ROOT}/guides/env.sh"
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_repo_setup]

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_fetch_router_values]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-coder-30b-torch-tpu-llm-d-multihost-v6e/router-values.yaml
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_fetch_router_values]

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_fetch_server_manifest]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-coder-30b-torch-tpu-llm-d-multihost-v6e/qwen3-coder-30b-pd-server.yaml
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_fetch_server_manifest]

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_fetch_benchmark_manifest]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-coder-30b-torch-tpu-llm-d-multihost-v6e/qwen3-coder-30b-benchmark-8k1k.yaml
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_fetch_benchmark_manifest]

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_server_logs]
for pod in "${RUN_NAME}-prefill-0" "${RUN_NAME}-prefill-0-1" "${RUN_NAME}-decode-0" "${RUN_NAME}-decode-0-1"; do
  kubectl wait --for=create "pod/${pod}" -n "${NAMESPACE}" --timeout=120s
done
kubectl wait --for=jsonpath='{.status.phase}'=Running --timeout=300s \
  pod -l run="${RUN_NAME}" -n "${NAMESPACE}"
kubectl logs -f -l run="${RUN_NAME}",leaderworkerset.sigs.k8s.io/worker-index=0 -c vllm-torchtpu \
  -n "${NAMESPACE}" --prefix=true
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_server_logs]

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_benchmark_logs]
# Wait for pod to be ready
kubectl wait --for=condition=Ready pod -l job-name="${RUN_NAME}-bench" -n "${NAMESPACE}" --timeout=300s

kubectl logs -n "${NAMESPACE}" -f job/"${RUN_NAME}-bench"
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_benchmark_logs]
