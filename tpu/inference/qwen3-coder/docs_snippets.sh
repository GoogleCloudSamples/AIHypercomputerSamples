#!/usr/bin/env bash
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

# [START hypercomputer_tpu_infer_qwen3_coder_auth]
gcloud auth login
# [END hypercomputer_tpu_infer_qwen3_coder_auth]

if [ "${TPU_TYPE}" = "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_download_manifest]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-coder/qwen3-coder-480b-multihost-disagg-v7x.yaml
# [END hypercomputer_tpu_infer_qwen3_coder_download_manifest]
elif [ "${TPU_TYPE}" = "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_download_manifest_v6e]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/tpu/inference/qwen3-coder/qwen3-coder-30b-multihost-disagg-v6e-2x4.yaml
# [END hypercomputer_tpu_infer_qwen3_coder_download_manifest_v6e]
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}" >&2
  exit 1
fi

# [START hypercomputer_tpu_infer_qwen3_coder_check_pods]
kubectl get pods -l 'app in (sglang-prefill,sglang-decode,sglang-router)'
# [END hypercomputer_tpu_infer_qwen3_coder_check_pods]

# [START hypercomputer_tpu_infer_qwen3_coder_logs]
_aihc_wait_sglang_ready() {
  local _interval=30 _max_polls=180 _poll=1
  local _prefill _decode _router _bad_pods
  while [ "${_poll}" -le "${_max_polls}" ]; do
    _bad_pods="$(kubectl get pods -l 'app in (sglang-prefill,sglang-decode,sglang-router)' \
      -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{" "}{range .status.containerStatuses[*]}{.state.waiting.reason}{" "}{.lastState.terminated.reason}{" "}{end}{"\n"}{end}' 2>/dev/null \
      | grep -wE 'Failed|CrashLoopBackOff|ImagePullBackOff|ErrImagePull|CreateContainerConfigError|InvalidImageName|OOMKilled' || true)"
    if [ -n "${_bad_pods}" ]; then
      printf 'Error: one or more SGLang Pods entered a failure state:\n%s\n' "${_bad_pods}" >&2
      printf 'Inspect with: kubectl describe pods -l "app in (sglang-prefill,sglang-decode,sglang-router)"\n' >&2
      return 1
    fi
    _prefill="$(kubectl get lws sglang-tpu-prefill -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    _decode="$(kubectl get lws sglang-tpu-decode -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    _router="$(kubectl get deployment sglang-router -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    if [ "${_prefill}" = "True" ] && [ "${_decode}" = "True" ] && [ "${_router}" = "True" ]; then
      echo "All SGLang workloads (prefill, decode, router) are Available."
      return 0
    fi
    printf '[%d/%d] Waiting for SGLang (prefill=%s, decode=%s, router=%s)...\n' \
      "${_poll}" "${_max_polls}" "${_prefill:-Pending}" "${_decode:-Pending}" "${_router:-Pending}"
    _poll=$((_poll + 1))
    sleep "${_interval}"
  done
  printf 'Error: timed out after %ds waiting for SGLang workloads to become Available.\n' "$((_interval * _max_polls))" >&2
  kubectl get pods -l 'app in (sglang-prefill,sglang-decode,sglang-router)' >&2 || true
  return 1
}
_aihc_wait_sglang_ready
# [END hypercomputer_tpu_infer_qwen3_coder_logs]

# [START hypercomputer_tpu_infer_qwen3_coder_port_forward]
kubectl port-forward service/sglang-service 8000:8000
# [END hypercomputer_tpu_infer_qwen3_coder_port_forward]

if [ "${TPU_TYPE}" = "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_test_inference]
curl -fsS --show-error -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "Qwen/Qwen3-Coder-480B-A35B-Instruct-FP8",
    "messages": [
      {"role": "user", "content": "Explain quicksort in two sentences."}
    ],
    "max_tokens": 60,
    "temperature": 0.0
  }'
# [END hypercomputer_tpu_infer_qwen3_coder_test_inference]
elif [ "${TPU_TYPE}" = "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_test_inference_v6e]
curl -fsS --show-error -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "Qwen/Qwen3-Coder-30B-A3B-Instruct-FP8",
    "messages": [
      {"role": "user", "content": "Explain quicksort in two sentences."}
    ],
    "max_tokens": 60,
    "temperature": 0.0
  }'
# [END hypercomputer_tpu_infer_qwen3_coder_test_inference_v6e]
fi
