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

if [[ "${SKIP_BENCHMARK:-false}" == "true" ]]; then
  echo "[$(date)] SKIP_BENCHMARK is true; skipping 8k/1k benchmark."
  exit 0
fi

if [[ -z "${VLLM_IMAGE:-}" || "${VLLM_IMAGE}" == "YOUR_VLLM_IMAGE" ]]; then
  export VLLM_IMAGE="vllm/vllm-torchtpu:v0.29.0@sha256:3976ccc1a69ffd361e0a7d2831fe317f6b685636014f426321a39ae02f8da0dc"
fi

if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  BENCHMARK_MANIFEST="${BENCHMARK_MANIFEST:-v6e_qwen3_benchmark_multihost_slice.yaml}"
  BENCHMARK_JOB="${BENCHMARK_JOB:-vllm-qwen3-30b-pd-disagg-v6e-tester}"
else
  BENCHMARK_MANIFEST="${BENCHMARK_MANIFEST:-v7x_qwen3_5_benchmark_multihost_slice.yaml}"
  BENCHMARK_JOB="${BENCHMARK_JOB:-vllm-qwen3-5-397b-pd-disagg-v7x-tester}"
fi

echo "[$(date)] ==================== Starting PD-Disaggregation 8k/1k benchmark (${BENCHMARK_MANIFEST})... ===================="

if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_benchmark_apply_v6e]
  kubectl delete job vllm-qwen3-30b-pd-disagg-v6e-tester --ignore-not-found
  envsubst '${VLLM_IMAGE}' < v6e_qwen3_benchmark_multihost_slice.yaml | kubectl apply -f -
  # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_benchmark_apply_v6e]
else
  # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_benchmark_apply]
  kubectl delete job vllm-qwen3-5-397b-pd-disagg-v7x-tester --ignore-not-found
  envsubst '${VLLM_IMAGE}' < v7x_qwen3_5_benchmark_multihost_slice.yaml | kubectl apply -f -
  # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_benchmark_apply]
fi

echo "Waiting for benchmark pod to be created and start running..."
pod_creation_timeout=300
elapsed=0
until [[ -n "$(kubectl get pods -l "job-name=${BENCHMARK_JOB}" --no-headers 2>/dev/null)" ]]; do
  if [[ "${elapsed}" -ge "${pod_creation_timeout}" ]]; then
    echo "Error: Timed out after ${pod_creation_timeout}s waiting for ${BENCHMARK_JOB} pod to be created." >&2
    kubectl describe "job/${BENCHMARK_JOB}" >&2 || true
    exit 1
  fi
  sleep 2
  elapsed=$((elapsed + 2))
done
if kubectl wait --for=condition=Ready pod -l "job-name=${BENCHMARK_JOB}" --timeout=600s; then
  kubectl logs -f "job/${BENCHMARK_JOB}" &
  LOG_PID=$!
  cleanup_logs() {
    kill "${LOG_PID}" 2>/dev/null || true
  }
  trap cleanup_logs EXIT
fi

_bench_deadline=$((SECONDS + 18000))
_bench_ok=false
while [[ "${SECONDS}" -lt "${_bench_deadline}" ]]; do
  if [[ "$(kubectl get job "${BENCHMARK_JOB}" -o jsonpath='{.status.conditions[?(@.type=="Complete")].status}' 2>/dev/null || true)" == "True" ]]; then
    _bench_ok=true
    break
  fi
  if [[ "$(kubectl get job "${BENCHMARK_JOB}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" == "True" ]]; then
    break
  fi
  sleep 15
done
if [[ "${_bench_ok}" != "true" ]]; then
  echo "Error: Benchmark job ${BENCHMARK_JOB} failed or timed out!" >&2
  kubectl describe "job/${BENCHMARK_JOB}" >&2 || true
  kubectl get pods -l "job-name=${BENCHMARK_JOB}" -o wide >&2 || true
  kubectl logs "job/${BENCHMARK_JOB}" --tail=200 >&2 || true
  exit 1
fi

echo "[$(date)] ==================== Benchmark completed successfully! ===================="
