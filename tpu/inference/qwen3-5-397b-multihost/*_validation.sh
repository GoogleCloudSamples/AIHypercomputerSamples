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

echo "[$(date)] ==================== Starting validation... ===================="

if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  JOBSET_NAME="${JOBSET_NAME:-vllm-qwen3-30b-pd-disagg-v6e}"
  MODEL_NAME="${MODEL_NAME:-Qwen/Qwen3-30B-A3B-FP8}"
  BENCHMARK_JOB="${BENCHMARK_JOB:-vllm-qwen3-30b-pd-disagg-v6e-tester}"
else
  JOBSET_NAME="${JOBSET_NAME:-vllm-qwen3-5-397b-pd-disagg-v7x}"
  MODEL_NAME="${MODEL_NAME:-Qwen/Qwen3.5-397B-A17B-FP8}"
  BENCHMARK_JOB="${BENCHMARK_JOB:-vllm-qwen3-5-397b-pd-disagg-v7x-tester}"
fi

PROXY_JOB="job/${JOBSET_NAME}-proxy-0"

echo "Verifying proxy pod for ${PROXY_JOB} is Ready..."
kubectl wait --for=condition=Ready --timeout=600s pod -l "job-name=${JOBSET_NAME}-proxy-0"

echo "Setting up port-forwarding to ${PROXY_JOB} on port 10000..."
kubectl port-forward "${PROXY_JOB}" 10000:10000 >/dev/null 2>&1 &
PORT_FORWARD_PID=$!

cleanup() {
  kill "${PORT_FORWARD_PID}" 2>/dev/null || true
}
trap cleanup EXIT

echo "Polling disaggregation proxy endpoint readiness..."
LIMIT=60
count=0
until curl -sf http://127.0.0.1:10000/healthcheck >/dev/null; do
  if [[ "${count}" -ge "${LIMIT}" ]]; then
    echo "Timeout waiting for disaggregation proxy endpoint to become healthy." >&2
    exit 1
  fi
  if ! kill -0 "${PORT_FORWARD_PID}" 2>/dev/null; then
    echo "Error: Port forwarding failed to start or died unexpectedly." >&2
    exit 1
  fi
  sleep 2
  count=$((count + 1))
done

echo "Executing test chat completion query to ${MODEL_NAME} via PD-Disaggregation proxy..."
RESPONSE=$(curl -fsS --max-time 180 http://127.0.0.1:10000/v1/chat/completions \
    -X POST \
    -H "Content-Type: application/json" \
    -d '{
        "model": "'"${MODEL_NAME}"'",
        "messages": [
            {"role": "user", "content": "What is the capital of France? City name only."}
        ],
        "chat_template_kwargs": {"enable_thinking": false},
        "max_completion_tokens": 1024,
        "temperature": 0.7,
        "top_p": 0.8,
        "top_k": 20
    }')

echo "Verifying JSON completion structure, finish_reason, and non-empty content..."
if echo "${RESPONSE}" | jq -es '
    if length != 1 then error("Expected one response") else .[0] end
    | .choices[0] as $choice
    | if .object == "chat.completion" and
         $choice.finish_reason == "stop" and
         ($choice.message.content | type == "string" and test("\\S"))
      then . else error(tojson) end'; then
  echo "Chat completion validation succeeded!"
else
  echo "Validation Failed! Expected chat.completion with finish_reason=stop and non-empty content. Response was:" >&2
  echo "${RESPONSE}" >&2
  exit 1
fi

if [[ "${SKIP_BENCHMARK:-false}" != "true" ]] && kubectl get job "${BENCHMARK_JOB}" >/dev/null 2>&1; then
  echo "Verifying benchmark logs from job/${BENCHMARK_JOB}..."
  BENCH_LOGS=$(kubectl logs "job/${BENCHMARK_JOB}")
  if echo "${BENCH_LOGS}" | grep -q "Serving Benchmark Result" && echo "${BENCH_LOGS}" | grep -q "BENCHMARK COMPLETED SUCCESSFULLY"; then
    echo "Benchmark validation succeeded!"
  else
    echo "Validation Failed! Expected 'Serving Benchmark Result' and 'BENCHMARK COMPLETED SUCCESSFULLY' in job/${BENCHMARK_JOB} logs:" >&2
    echo "${BENCH_LOGS}" >&2
    exit 1
  fi
fi

echo "[$(date)] ==================== Validation passed! ===================="
