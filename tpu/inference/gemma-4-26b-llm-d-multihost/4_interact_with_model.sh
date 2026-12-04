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

echo "[$(date)] ==================== Sending a chat completion request through the llm-d router... ===================="
# [START hypercomputer_tpu_infer_gemma4_26b_llm_d_interact]
kubectl exec -n "${NAMESPACE}" "${RUN_NAME}-server-0" -- \
  curl -sS "http://${RUN_NAME}-epp:8000/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d '{
      "model": "google/gemma-4-26B-A4B-it",
      "messages": [
        {"role": "user", "content": "Hello! Tell me a joke."}
      ],
      "max_tokens": 128,
      "temperature": 0.7
    }' | jq .
# [END hypercomputer_tpu_infer_gemma4_26b_llm_d_interact]

echo "[$(date)] ==================== Interaction with the model finished. ===================="
