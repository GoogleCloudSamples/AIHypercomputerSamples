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

: "${VLLM_IMAGE:?VLLM_IMAGE must be set (see 0_env.sh)}"
: "${ZONE:?ZONE must be set (see 0_env.sh)}"

# Pre-flight: make sure the LWS admission webhooks answer reliably before the
# real apply. A server-side dry run goes through mutating/validating webhooks
# without persisting anything. Require several consecutive successes because
# webhook calls are load-balanced across all LWS controller replicas.
echo "Verifying LWS admission webhooks with a server-side dry run..."
REQUIRED_SUCCESSES=3
SUCCESSES=0
LAST_ERROR=""
for attempt in $(seq 1 30); do
  if DRY_RUN_ERR=$(envsubst '$ZONE $VLLM_IMAGE' < gemma4-26b-multihost-v6e-2x4.yaml \
      | kubectl apply --dry-run=server -f - 2>&1 >/dev/null); then
    SUCCESSES=$((SUCCESSES + 1))
    if [ "${SUCCESSES}" -ge "${REQUIRED_SUCCESSES}" ]; then
      echo "LWS admission webhooks are ready."
      break
    fi
  else
    SUCCESSES=0
    LAST_ERROR="${DRY_RUN_ERR}"
    echo "  LWS webhook not ready yet (attempt ${attempt}/30), retrying in 5s..."
  fi
  sleep 5
done

if [ "${SUCCESSES}" -lt "${REQUIRED_SUCCESSES}" ]; then
  echo "Error: LWS admission webhooks did not become ready in time." >&2
  if [ -n "${LAST_ERROR}" ]; then
    echo "Last error: ${LAST_ERROR}" >&2
  fi
  exit 1
fi

# [START hypercomputer_tpu_infer_gemma4_26b_deploy]
envsubst '$ZONE $VLLM_IMAGE' < gemma4-26b-multihost-v6e-2x4.yaml | kubectl apply -f -
# [END hypercomputer_tpu_infer_gemma4_26b_deploy]

echo "Deploying the model and tracking progress..."
# [START hypercomputer_tpu_infer_gemma4_26b_deploy_wait]
# [START_EXCLUDE silent]
(
  set -euo pipefail
  for attempt in $(seq 1 300); do
    if kubectl get pod -l leaderworkerset.sigs.k8s.io/name=vllm-tpu-gemma4-26b -o jsonpath='{.items[*].status.initContainerStatuses[0].state}' 2>/dev/null | grep -E "running|terminated" >/dev/null; then
      break
    fi
    if [ "${attempt}" -eq 300 ]; then
      echo "Error: timed out waiting for prefetch-model InitContainer to start." >&2
      exit 1
    fi
    sleep 2
  done
# [END_EXCLUDE]
# Stream logs from the InitContainer to monitor model download
kubectl logs -f -l leaderworkerset.sigs.k8s.io/name=vllm-tpu-gemma4-26b -c prefetch-model --prefix
# [START_EXCLUDE silent]
  if kubectl get pod -l leaderworkerset.sigs.k8s.io/name=vllm-tpu-gemma4-26b -o jsonpath='{.items[*].status.initContainerStatuses[0].state.terminated.exitCode}' 2>/dev/null | grep -E '(^| )[1-9]' >/dev/null; then
    echo "Error: prefetch-model InitContainer failed." >&2
    exit 1
  fi
  kubectl wait --for=jsonpath='{.status.phase}'=Running --timeout=300s \
    pod -l leaderworkerset.sigs.k8s.io/name=vllm-tpu-gemma4-26b
  kubectl logs -f -l leaderworkerset.sigs.k8s.io/name=vllm-tpu-gemma4-26b --prefix &
  LOG_PID=$!
  trap 'kill "${LOG_PID}" 2>/dev/null || true' EXIT INT TERM
# [END_EXCLUDE]

# Wait for the leader Pod to become Ready
kubectl wait --for=condition=Ready --timeout=3600s \
  pod -l leaderworkerset.sigs.k8s.io/name=vllm-tpu-gemma4-26b,role=leader
# [START_EXCLUDE silent]
)
# [END_EXCLUDE]
# [END hypercomputer_tpu_infer_gemma4_26b_deploy_wait]
