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

BENCHMARK_JOB="${RUN_NAME}-bench"

echo "[$(date)] ==================== Starting ${MODEL} 8k/1k benchmark (job/${BENCHMARK_JOB})... ===================="
# Remove any job left over from a previous run
kubectl delete job "${BENCHMARK_JOB}" -n "${NAMESPACE}" --ignore-not-found --wait=true

# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_benchmark_apply]
envsubst '${RUN_NAME} ${VLLM_IMAGE} ${MODEL}' < qwen3-coder-30b-benchmark-8k1k.yaml | kubectl apply -n "${NAMESPACE}" -f -
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_benchmark_apply]

echo "Waiting for the benchmark pod to start running..."
kubectl wait --for=create pod -l job-name="${BENCHMARK_JOB}" -n "${NAMESPACE}" --timeout=300s
if ! kubectl wait --for=condition=Ready pod -l job-name="${BENCHMARK_JOB}" -n "${NAMESPACE}" --timeout=600s; then
  echo "Error: benchmark pod did not start running." >&2
  kubectl describe pod -l job-name="${BENCHMARK_JOB}" -n "${NAMESPACE}" >&2 || true
  exit 1
fi

echo "Streaming benchmark logs..."
kubectl logs -n "${NAMESPACE}" -f "job/${BENCHMARK_JOB}" &
log_pid=$!
cleanup_logs() {
  kill "${log_pid}" 2>/dev/null || true
}
trap cleanup_logs EXIT

# Wait for either completion or failure of the job, whichever comes first
TIMEOUT=3600
elapsed=0
while true; do
  succeeded=$(kubectl get job "${BENCHMARK_JOB}" -n "${NAMESPACE}" -o jsonpath='{.status.succeeded}' 2>/dev/null || true)
  failed=$(kubectl get job "${BENCHMARK_JOB}" -n "${NAMESPACE}" -o jsonpath='{.status.failed}' 2>/dev/null || true)
  if [[ "${succeeded:-0}" -ge 1 ]]; then
    break
  fi
  if [[ "${failed:-0}" -ge 1 ]]; then
    echo "Error: benchmark job ${BENCHMARK_JOB} failed." >&2
    kubectl logs -n "${NAMESPACE}" "job/${BENCHMARK_JOB}" --tail=200 >&2 || true
    exit 1
  fi
  if [[ "${elapsed}" -ge "${TIMEOUT}" ]]; then
    echo "Error: benchmark job ${BENCHMARK_JOB} did not finish within ${TIMEOUT}s." >&2
    kubectl describe job "${BENCHMARK_JOB}" -n "${NAMESPACE}" >&2 || true
    exit 1
  fi
  sleep 15
  elapsed=$((elapsed + 15))
done

echo "[$(date)] ==================== Benchmark completed successfully ===================="
