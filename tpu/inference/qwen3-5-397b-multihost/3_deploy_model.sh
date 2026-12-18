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

if [[ -z "${VLLM_IMAGE:-}" || "${VLLM_IMAGE}" == "YOUR_VLLM_IMAGE" ]]; then
  export VLLM_IMAGE="vllm/vllm-torchtpu:v0.29.0@sha256:3976ccc1a69ffd361e0a7d2831fe317f6b685636014f426321a39ae02f8da0dc"
fi

if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  SERVER_MANIFEST="${SERVER_MANIFEST:-v6e_qwen3_server_multihost_slice.yaml}"
  JOBSET_NAME="${JOBSET_NAME:-vllm-qwen3-30b-pd-disagg-v6e}"
else
  SERVER_MANIFEST="${SERVER_MANIFEST:-v7x_qwen3_5_server_multihost_slice.yaml}"
  JOBSET_NAME="${JOBSET_NAME:-vllm-qwen3-5-397b-pd-disagg-v7x}"
fi

echo "[$(date)] ==================== Deploying the vLLM server JobSet (${SERVER_MANIFEST})... ===================="
_applied=false
for i in {1..12}; do
  if envsubst '${GCS_BUCKET} ${VLLM_IMAGE}' < "${SERVER_MANIFEST}" | kubectl apply -f -; then
    _applied=true
    break
  fi
  echo "JobSet webhook not ready yet, retrying in 5 seconds..."
  sleep 5
done
if [[ "${_applied}" != "true" ]]; then
  echo "Error: Failed to apply ${SERVER_MANIFEST} after 12 attempts." >&2
  exit 1
fi

echo "Waiting for prefill, decode, and proxy pods to be created..."
pod_creation_timeout=300
elapsed=0
until [[ $(kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" --no-headers 2>/dev/null | wc -l) -ge 5 ]]; do
  if [[ "${elapsed}" -ge "${pod_creation_timeout}" ]]; then
    echo "Error: Timed out after ${pod_creation_timeout}s waiting for JobSet ${JOBSET_NAME} pods to be created." >&2
    kubectl describe jobset "${JOBSET_NAME}" >&2 || true
    kubectl get jobs -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" >&2 || true
    exit 1
  fi
  sleep 5
  elapsed=$((elapsed + 5))
done

echo "Waiting for all pods in JobSet ${JOBSET_NAME} to be scheduled and initialized..."
if ! kubectl wait --for=condition=Initialized --timeout=1800s pod -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}"; then
  echo "Error: Pods in JobSet ${JOBSET_NAME} failed to initialize within 30 minutes!" >&2
  kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" -o wide >&2 || true
  kubectl describe pod -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" >&2 || true
  exit 1
fi

echo "Waiting for all pods in JobSet ${JOBSET_NAME} to reach Ready state..."
if ! kubectl wait --for=condition=Ready --timeout=1800s pod -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}"; then
  echo "Error: Pods in JobSet ${JOBSET_NAME} failed to reach Ready state within 30 minutes!" >&2
  kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" -o wide >&2 || true
  kubectl describe pod -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" >&2 || true
  exit 1
fi

echo "Streaming prefill and decode head node logs while waiting for vLLM compilation and startup (~30-45 minutes)..."
kubectl logs "job/${JOBSET_NAME}-prefill-0" -f --prefix=true &
PREFILL_LOG_PID=$!
kubectl logs "job/${JOBSET_NAME}-decode-0" -f --prefix=true &
DECODE_LOG_PID=$!

cleanup_logs() {
  kill "${PREFILL_LOG_PID}" "${DECODE_LOG_PID}" 2>/dev/null || true
}
trap cleanup_logs EXIT

timeout=7200
interval=15
elapsed=0
prefill_ready=false
decode_ready=false

while [[ "${prefill_ready}" != "true" || "${decode_ready}" != "true" ]]; do
  if [[ "$(kubectl get jobset "${JOBSET_NAME}" -o jsonpath='{.status.terminalState}' 2>/dev/null)" == "Failed" ]]; then
    echo "Error: JobSet ${JOBSET_NAME} entered Failed state!" >&2
    kubectl describe jobset "${JOBSET_NAME}" >&2 || true
    exit 1
  fi

  if [[ "${elapsed}" -ge "${timeout}" ]]; then
    echo "Error: Timed out after ${timeout}s waiting for prefill and decode vLLM servers to finish startup." >&2
    kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${JOBSET_NAME}" -o wide >&2 || true
    kubectl logs "job/${JOBSET_NAME}-prefill-0" --tail=100 >&2 || true
    kubectl logs "job/${JOBSET_NAME}-decode-0" --tail=100 >&2 || true
    exit 1
  fi

  if kubectl logs "job/${JOBSET_NAME}-prefill-0" --tail=200 2>/dev/null | grep -q "Application startup complete."; then
    prefill_ready=true
  fi
  if kubectl logs "job/${JOBSET_NAME}-decode-0" --tail=200 2>/dev/null | grep -q "Application startup complete."; then
    decode_ready=true
  fi

  if [[ "${prefill_ready}" == "true" && "${decode_ready}" == "true" ]]; then
    break
  fi

  sleep "${interval}"
  elapsed=$((elapsed + interval))
done

echo "[$(date)] ==================== Prefill, Decode, and Proxy servers are up and ready! ===================="
