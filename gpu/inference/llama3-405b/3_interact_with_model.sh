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

echo "Waiting for Dynamo frontend Pod and model registration to be ready..."
timeout=120
interval=2
elapsed=0
while true; do
  ROUTER_POD=$(kubectl get pod --field-selector=status.phase=Running -l 'nvidia.com/dynamo-component-type=frontend' -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  if [[ -n "${ROUTER_POD}" ]] && kubectl exec "${ROUTER_POD}" -- curl -sf http://127.0.0.1:8000/v1/models 2>/dev/null | grep -q "Llama-3.1-405B-Instruct-FP8"; then
    break
  fi
  if [[ "${elapsed}" -ge "${timeout}" ]]; then
    echo "Error: Timeout waiting for Dynamo frontend model registration to be ready." >&2
    exit 1
  fi
  sleep "${interval}"
  elapsed=$((elapsed + interval))
done

echo "[$(date)] ==================== Sending chat completion request to Llama 3.1 405B... ===================="
# [START hypercomputer_gpu_infer_llama3_405b_interact]
ROUTER_POD=$(kubectl get pod --field-selector=status.phase=Running -l 'nvidia.com/dynamo-component-type=frontend' -o jsonpath='{.items[0].metadata.name}')
kubectl exec "${ROUTER_POD:?}" -- \
  curl -fsS http://127.0.0.1:8000/v1/chat/completions \
    -H "Content-Type: application/json" \
    -d '{
      "model": "nvidia/Llama-3.1-405B-Instruct-FP8",
      "messages": [{"role": "user", "content": "Explain KV-cache disaggregation in one sentence."}],
      "max_tokens": 64
    }' | jq .
# [END hypercomputer_gpu_infer_llama3_405b_interact]
echo "[$(date)] ==================== Interaction with the model finished. ===================="
