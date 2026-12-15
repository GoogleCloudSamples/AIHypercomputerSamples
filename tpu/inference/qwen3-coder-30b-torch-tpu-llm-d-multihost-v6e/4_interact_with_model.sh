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
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_interact]
PROMPT="$(printf 'Explain how balanced binary search trees work and compare AVL trees with red-black trees. %.0s' {1..20})Summarize in 3 concise bullet points."

kubectl exec -n "${NAMESPACE}" "${RUN_NAME}-prefill-0" -- \
  curl -sS "http://${RUN_NAME}-epp:8000/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg model "${MODEL}" --arg prompt "${PROMPT}" '{
      model: $model,
      messages: [{role: "user", content: $prompt}],
      max_tokens: 128,
      temperature: 0.7
    }')" | jq .
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_interact]

echo "[$(date)] ==================== Interaction with the model finished. ===================="
