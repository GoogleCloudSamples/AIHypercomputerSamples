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

kubectl port-forward service/sglang-service 8000:8000 >/dev/null 2>&1 &
PORT_FORWARD_PID=$!
trap 'kill "${PORT_FORWARD_PID}" 2>/dev/null || true' EXIT

echo "Waiting for port-forwarded SGLang router endpoint on localhost:8000..."
READY=0
for _attempt in $(seq 1 30); do
  if ! kill -0 "${PORT_FORWARD_PID}" 2>/dev/null; then
    echo "Error: kubectl port-forward exited unexpectedly." >&2
    exit 1
  fi
  if curl -fsS http://127.0.0.1:8000/health >/dev/null 2>&1 || \
     curl -fsS http://127.0.0.1:8000/health_generate >/dev/null 2>&1; then
    READY=1
    break
  fi
  sleep 2
done
if [ "${READY}" -ne 1 ]; then
  echo "Error: timed out waiting for SGLang router health endpoint on localhost:8000." >&2
  exit 1
fi

if [ "${TPU_TYPE}" = "v7x" ]; then
RESPONSE=$(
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
)
elif [ "${TPU_TYPE}" = "v6e" ]; then
RESPONSE=$(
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
)
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}" >&2
  exit 1
fi

printf '%s\n' "${RESPONSE}"
if command -v python3 >/dev/null 2>&1; then
  printf '%s' "${RESPONSE}" | python3 -c '
import json, sys
data = json.load(sys.stdin)
choices = data.get("choices") or []
content = (choices[0].get("message") or {}).get("content", "") if choices else ""
if data.get("object") != "chat.completion" or not content.strip():
    sys.stderr.write("Validation failed: response is not a valid non-empty chat.completion JSON.\n")
    sys.exit(1)
'
elif ! printf '%s' "${RESPONSE}" | grep -q '"object":[[:space:]]*"chat.completion"'; then
  echo "Validation failed: response did not contain a valid chat.completion JSON payload." >&2
  exit 1
fi
echo "Chat completion validation succeeded."
