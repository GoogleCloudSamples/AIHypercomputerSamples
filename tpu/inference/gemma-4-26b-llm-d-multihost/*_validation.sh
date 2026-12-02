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

LEADER_POD="${RUN_NAME}-server-0"
BENCHMARK_JOB="${RUN_NAME}-bench"
ROUTER_URL="http://${RUN_NAME}-epp:8000"

echo "Verifying the llm-d router pod is Ready..."
kubectl wait --for=condition=Ready --timeout=300s pod \
  -l llm-d-router-standalone="${RUN_NAME}-epp" -n "${NAMESPACE}"

echo "Verifying both Gemma 4 leader pods are Ready..."
kubectl wait --for=condition=Ready --timeout=1800s \
  pod -l leaderworkerset.sigs.k8s.io/name="${RUN_NAME}-server",leaderworkerset.sigs.k8s.io/worker-index=0 \
  -n "${NAMESPACE}"
ready_leaders=$(kubectl get pods -n "${NAMESPACE}" \
  -l leaderworkerset.sigs.k8s.io/name="${RUN_NAME}-server",leaderworkerset.sigs.k8s.io/worker-index=0 \
  -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' | grep -c True || true)
if [[ "${ready_leaders}" -lt 2 ]]; then
  echo "Validation failed: expected 2 Ready leader pods, found ${ready_leaders}." >&2
  kubectl get pods -n "${NAMESPACE}" -l run="${RUN_NAME}" -o wide >&2 || true
  exit 1
fi
echo "Found ${ready_leaders} Ready leader pods."

echo "Verifying the router lists ${MODEL} at ${ROUTER_URL}/v1/models..."
models_response=$(kubectl exec -n "${NAMESPACE}" "${LEADER_POD}" -- \
  curl -sSf "${ROUTER_URL}/v1/models")
if ! echo "${models_response}" | jq -e --arg m "${MODEL}" '.data[] | select(.id == $m)' >/dev/null; then
  echo "Validation failed: ${MODEL} not served through the router. Response was:" >&2
  echo "${models_response}" >&2
  exit 1
fi

echo "Sending a chat completion request through the llm-d router..."
response=$(kubectl exec -n "${NAMESPACE}" "${LEADER_POD}" -- \
  curl -sSf "${ROUTER_URL}/v1/chat/completions" \
    -H "Content-Type: application/json" \
    -d "{
      \"model\": \"${MODEL}\",
      \"messages\": [
        {\"role\": \"user\", \"content\": \"Hello! Tell me a joke.\"}
      ],
      \"max_tokens\": 128,
      \"temperature\": 0.7
    }")
echo "${response}" | jq .
if echo "${response}" | jq -e '.object == "chat.completion" and (.choices[0].message.content | length > 0)' >/dev/null; then
  echo "Chat completion validation succeeded!"
else
  echo "Validation failed: expected a non-empty chat.completion response." >&2
  exit 1
fi

echo "Verifying benchmark logs from job/${BENCHMARK_JOB}..."
if ! bench_logs=$(kubectl logs -n "${NAMESPACE}" "job/${BENCHMARK_JOB}" 2>&1); then
  echo "Validation failed: could not read logs from job/${BENCHMARK_JOB}:" >&2
  echo "${bench_logs}" >&2
  exit 1
fi
if ! echo "${bench_logs}" | grep -q "Serving Benchmark Result"; then
  echo "Validation failed: 'Serving Benchmark Result' not found in benchmark logs:" >&2
  echo "${bench_logs}" | tail -n 100 >&2
  exit 1
fi
successful=$(echo "${bench_logs}" | awk -F: '/^Successful requests:/ {gsub(/ /, "", $2); print $2}' | tail -n 1)
if [[ -z "${successful}" || "${successful}" -eq 0 ]]; then
  echo "Validation failed: no successful benchmark requests reported." >&2
  echo "${bench_logs}" | tail -n 100 >&2
  exit 1
fi
echo "${bench_logs}" | sed -n '/Serving Benchmark Result/,/^==================================================/p'
echo "Benchmark validation succeeded: ${successful} successful requests."

echo "[$(date)] ==================== Validation passed ===================="
