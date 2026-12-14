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

# Make sure the LWS admission webhooks answer reliably before the real apply
echo "Verifying LWS admission webhooks with a server-side dry run..."
REQUIRED_SUCCESSES=3
successes=0
last_error=""
for attempt in $(seq 1 30); do
  if dry_run_err=$(envsubst '${RUN_NAME} ${VLLM_IMAGE} ${SIDECAR_IMAGE} ${MODEL}' < qwen3-coder-30b-pd-server.yaml \
      | kubectl apply --dry-run=server -n "${NAMESPACE}" -f - 2>&1 >/dev/null); then
    successes=$((successes + 1))
    if [[ "${successes}" -ge "${REQUIRED_SUCCESSES}" ]]; then
      echo "LWS admission webhooks are ready."
      break
    fi
  else
    successes=0
    last_error="${dry_run_err}"
    echo "LWS webhook not ready yet (attempt ${attempt}/30), retrying in 5s..."
  fi
  sleep 5
done
if [[ "${successes}" -lt "${REQUIRED_SUCCESSES}" ]]; then
  echo "Error: LWS admission webhooks did not become ready in time." >&2
  if [[ -n "${last_error}" ]]; then
    echo "Last error: ${last_error}" >&2
  fi
  exit 1
fi

echo "[$(date)] ==================== Deploying the vLLM TorchTPU ${MODEL} server... ===================="
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_deploy]
envsubst '${RUN_NAME} ${VLLM_IMAGE} ${SIDECAR_IMAGE} ${MODEL}' < qwen3-coder-30b-pd-server.yaml | kubectl apply -n "${NAMESPACE}" -f -
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_deploy]

echo "Waiting for the LeaderWorkerSet pods to be created and running..."
for pod in "${RUN_NAME}-prefill-0" "${RUN_NAME}-prefill-0-1" "${RUN_NAME}-decode-0" "${RUN_NAME}-decode-0-1"; do
  kubectl wait --for=create "pod/${pod}" -n "${NAMESPACE}" --timeout=300s
done
if ! kubectl wait --for=jsonpath='{.status.phase}'=Running --timeout=1800s \
    pod -l run="${RUN_NAME}",llm-d.ai/guide=pd-disaggregation -n "${NAMESPACE}"; then
  echo "Error: server pods did not start running within 30 minutes." >&2
  kubectl describe pod -l run="${RUN_NAME}",llm-d.ai/guide=pd-disaggregation -n "${NAMESPACE}" >&2 || true
  exit 1
fi

echo "Streaming leader logs while waiting for both replicas to become Ready..."
kubectl logs -f -l run="${RUN_NAME}",leaderworkerset.sigs.k8s.io/worker-index=0 -c vllm-torchtpu \
  -n "${NAMESPACE}" --prefix=true --max-log-requests=4 &
log_pid=$!
cleanup_logs() {
  kill "${log_pid}" 2>/dev/null || true
}
trap cleanup_logs EXIT

# The readinessProbe on the leader pods only succeeds once /v1/models returns 200,
# which happens after weight download and XLA compilation finish
if ! kubectl wait --for=condition=Ready --timeout=3600s \
    pod -l run="${RUN_NAME}",llm-d.ai/guide=pd-disaggregation,leaderworkerset.sigs.k8s.io/worker-index=0 \
    -n "${NAMESPACE}"; then
  echo "Error: leader pods did not become Ready within 60 minutes." >&2
  kubectl describe pod -l run="${RUN_NAME}",llm-d.ai/guide=pd-disaggregation -n "${NAMESPACE}" >&2 || true
  kubectl logs -l run="${RUN_NAME}",llm-d.ai/guide=pd-disaggregation -n "${NAMESPACE}" -c vllm-torchtpu \
    --prefix=true --tail=200 --max-log-requests=4 >&2 || true
  exit 1
fi

echo "[$(date)] ==================== ${MODEL} prefill and decode replicas are Ready ===================="
