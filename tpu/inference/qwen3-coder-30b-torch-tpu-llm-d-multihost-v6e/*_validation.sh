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

PREFILL_POD="${RUN_NAME}-prefill-0"
DECODE_POD="${RUN_NAME}-decode-0"
BENCHMARK_JOB="${RUN_NAME}-bench"
ROUTER_URL="http://${RUN_NAME}-epp:8000"
EXPECTED_PROMPTS=512

echo "Verifying the llm-d router pod is Ready..."
kubectl wait --for=condition=Ready --timeout=300s pod \
  -l llm-d-router-standalone="${RUN_NAME}-epp" -n "${NAMESPACE}"

echo "Verifying the prefill and decode leader pods are Ready..."
kubectl wait --for=condition=Ready --timeout=1800s \
  pod "${PREFILL_POD}" "${DECODE_POD}" -n "${NAMESPACE}"

echo "Verifying the routing-proxy sidecar is Ready in ${DECODE_POD}..."
sidecar_ready=$(kubectl get pod "${DECODE_POD}" -n "${NAMESPACE}" \
  -o jsonpath='{.status.initContainerStatuses[?(@.name=="routing-proxy")].ready}')
if [[ "${sidecar_ready}" != "true" ]]; then
  echo "Validation failed: routing-proxy sidecar is not Ready in ${DECODE_POD}." >&2
  kubectl describe pod "${DECODE_POD}" -n "${NAMESPACE}" >&2 || true
  exit 1
fi

echo "Verifying prefill and decode run on separate TPU node pools..."
get_nodepool() {
  local node
  node=$(kubectl get pod "$1" -n "${NAMESPACE}" -o jsonpath='{.spec.nodeName}')
  kubectl get node "${node}" -o jsonpath='{.metadata.labels.cloud\.google\.com/gke-nodepool}'
}
prefill_pool=$(get_nodepool "${PREFILL_POD}")
prefill_worker_pool=$(get_nodepool "${PREFILL_POD}-1")
decode_pool=$(get_nodepool "${DECODE_POD}")
decode_worker_pool=$(get_nodepool "${DECODE_POD}-1")
echo "Prefill node pools: ${prefill_pool}, ${prefill_worker_pool}"
echo "Decode node pools: ${decode_pool}, ${decode_worker_pool}"
if [[ "${prefill_pool}" != "${prefill_worker_pool}" || "${decode_pool}" != "${decode_worker_pool}" ]]; then
  echo "Validation failed: pods of the same role are on different node pools." >&2
  exit 1
fi
if [[ "${prefill_pool}" == "${decode_pool}" ]]; then
  echo "Validation failed: prefill and decode are on the same node pool." >&2
  exit 1
fi

echo "Sending a code completion request to /v1/completions through the llm-d router..."
response=$(kubectl exec -n "${NAMESPACE}" "${PREFILL_POD}" -- \
  curl -sSf "${ROUTER_URL}/v1/completions" \
    -H "Content-Type: application/json" \
    -d "{
      \"model\": \"${MODEL}\",
      \"prompt\": \"def fibonacci(n):\\n\",
      \"max_tokens\": 96,
      \"temperature\": 0
    }")
echo "${response}" | jq .
completion_text=$(echo "${response}" | jq -r '.choices[0].text')
if [[ "${completion_text}" == *"return"* ]]; then
  echo "Code completion validation succeeded!"
else
  echo "Validation failed: expected the generated code to contain a return statement." >&2
  exit 1
fi

echo "Verifying benchmark logs from job/${BENCHMARK_JOB}..."
bench_logs=$(kubectl logs -n "${NAMESPACE}" "job/${BENCHMARK_JOB}")
if ! echo "${bench_logs}" | grep -q "Serving Benchmark Result"; then
  echo "Validation failed: 'Serving Benchmark Result' not found in benchmark logs." >&2
  echo "${bench_logs}" | tail -n 100 >&2
  exit 1
fi
successful=$(echo "${bench_logs}" | grep "^Successful requests:" | awk '{print $NF}')
failed=$(echo "${bench_logs}" | grep "^Failed requests:" | awk '{print $NF}' || true)
if [[ "${successful}" != "${EXPECTED_PROMPTS}" || "${failed:-0}" != "0" ]]; then
  echo "Validation failed: expected ${EXPECTED_PROMPTS} successful and 0 failed requests, got ${successful} successful and ${failed:-0} failed." >&2
  exit 1
fi
echo "${bench_logs}" | sed -n '/Serving Benchmark Result/,/^==================================================/p'
echo "Benchmark validation succeeded: ${successful} successful requests."

# Each request is handled by both the prefill (port 8000) and decode (port 8200) vLLM servers
echo "Verifying both the prefill and decode vLLM servers handled the requests..."
get_served_requests() {
  kubectl exec -n "${NAMESPACE}" "$1" -c vllm-torchtpu -- \
    curl -sSf "http://127.0.0.1:$2/metrics" \
    | grep "^vllm:request_success_total" \
    | awk '{sum += $NF} END {printf "%d", sum}' || true
}
prefill_served=$(get_served_requests "${PREFILL_POD}" 8000)
decode_served=$(get_served_requests "${DECODE_POD}" 8200)
echo "Prefill served ${prefill_served} requests; decode served ${decode_served} requests."
if [[ "${prefill_served}" -lt "${EXPECTED_PROMPTS}" || "${decode_served}" -lt "${EXPECTED_PROMPTS}" ]]; then
  echo "Validation failed: expected at least ${EXPECTED_PROMPTS} requests on both prefill and decode." >&2
  exit 1
fi

echo "[$(date)] ==================== Validation passed ===================="
