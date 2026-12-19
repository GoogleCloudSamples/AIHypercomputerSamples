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

if [ "${TPU_TYPE}" == "v7x" ]; then
  MANIFEST="qwen3-coder-480b-multihost-disagg-v7x.yaml"
elif [ "${TPU_TYPE}" == "v6e" ]; then
  MANIFEST="qwen3-coder-30b-multihost-disagg-v6e-2x4.yaml"
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}"
  exit 1
fi

# Retry a server-side dry run until the LWS admission webhook is reachable from the API server
echo "Waiting for the LWS admission webhook to accept requests..."
for attempt in $(seq 1 20); do
  if envsubst '$SGLANG_IMAGE' < "${MANIFEST}" | kubectl apply --dry-run=server -f - > /dev/null; then
    echo "LWS admission webhook is reachable."
    break
  fi
  if [ "${attempt}" -eq 20 ]; then
    echo "LWS admission webhook is still unreachable after ${attempt} attempts."
    exit 1
  fi
  echo "Server-side dry run failed (attempt ${attempt}/20), retrying in 30s..."
  sleep 30
done

if [ "${TPU_TYPE}" == "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_apply_manifest]
envsubst '$SGLANG_IMAGE' < qwen3-coder-480b-multihost-disagg-v7x.yaml | kubectl apply -f -
# [END hypercomputer_tpu_infer_qwen3_coder_apply_manifest]
elif [ "${TPU_TYPE}" == "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_apply_manifest_v6e]
envsubst '$SGLANG_IMAGE' < qwen3-coder-30b-multihost-disagg-v6e-2x4.yaml | kubectl apply -f -
# [END hypercomputer_tpu_infer_qwen3_coder_apply_manifest_v6e]
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}"
  exit 1
fi

kubectl wait --for=condition=Available --timeout=5400s lws/sglang-tpu-prefill lws/sglang-tpu-decode
kubectl wait --for=condition=Available --timeout=5400s deployment/sglang-router
