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

if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-vllm-qwen3}"
  SERVICE_NAME="${SERVICE_NAME:-vllm-qwen3-service}"
  MODEL_NAME="${MODEL_NAME:-Qwen/Qwen3-30B-A3B-FP8}"
else
  DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-vllm-qwen3-5}"
  SERVICE_NAME="${SERVICE_NAME:-vllm-qwen3-5-service}"
  MODEL_NAME="${MODEL_NAME:-Qwen/Qwen3.5-397B-A17B-FP8}"
fi

echo "Waiting for ${SERVICE_NAME} health endpoint to be ready..."
TIMEOUT=60
INTERVAL=2
ELAPSED=0
until kubectl exec "deployment/${DEPLOYMENT_NAME}" -c vllm-tpu -- \
    sh -c "curl -sf http://${SERVICE_NAME}:8000/health >/dev/null || curl -sf http://${SERVICE_NAME}:8000/ping >/dev/null" 2>/dev/null; do
  if [[ "${ELAPSED}" -ge "${TIMEOUT}" ]]; then
    echo "Error: Timeout waiting for ${SERVICE_NAME} to be ready." >&2
    exit 1
  fi
  sleep "${INTERVAL}"
  ELAPSED=$((ELAPSED + INTERVAL))
done

echo "[$(date)] ==================== Sending chat completion request to ${MODEL_NAME}... ===================="
if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  # [START hypercomputer_tpu_infer_qwen3_5_397b_interact_v6]
  kubectl exec deployment/vllm-qwen3 -c vllm-tpu -- \
    curl -fsS http://vllm-qwen3-service:8000/v1/chat/completions \
      -H "Content-Type: application/json" \
      -d '{
          "model": "Qwen/Qwen3-30B-A3B-FP8",
          "messages": [
              {"role": "user", "content": "Hello! Tell me a joke."}
          ],
          "chat_template_kwargs": {"enable_thinking": false},
          "max_tokens": 1024,
          "temperature": 0.7
      }' | jq .
  # [END hypercomputer_tpu_infer_qwen3_5_397b_interact_v6]
else
  # [START hypercomputer_tpu_infer_qwen3_5_397b_interact]
  kubectl exec deployment/vllm-qwen3-5 -c vllm-tpu -- \
    curl -fsS http://vllm-qwen3-5-service:8000/v1/chat/completions \
      -H "Content-Type: application/json" \
      -d '{
          "model": "Qwen/Qwen3.5-397B-A17B-FP8",
          "messages": [
              {"role": "user", "content": "Hello! Tell me a joke."}
          ],
          "chat_template_kwargs": {"enable_thinking": false},
          "max_tokens": 1024,
          "temperature": 0.7
      }' | jq .
  # [END hypercomputer_tpu_infer_qwen3_5_397b_interact]
fi
echo "[$(date)] ==================== Interaction with the model finished. ===================="
