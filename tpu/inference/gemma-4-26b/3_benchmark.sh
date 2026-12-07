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

LEADER_POD="vllm-tpu-gemma4-26b-0"
NUM_PROMPTS=250
MAX_BENCHMARK_ATTEMPTS=3
BENCHMARK_LOG="$(mktemp)"
trap 'rm -f "${BENCHMARK_LOG}"' EXIT

# GKE may run background control-plane operations (e.g. RESIZE_CLUSTER or
# PatchCluster) shortly after cluster/node-pool creation, resetting kubectl
# exec streams or briefly refusing API connections. Wait for active operations
# before running kubectl commands.
wait_for_gke_operations() {
  local attempt active_ops
  if [ -z "${PROJECT_ID:-}" ] || [ -z "${REGION:-}" ] || [ -z "${CLUSTER_NAME:-}" ]; then
    return 0
  fi
  echo "Waiting for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
  for ((attempt = 1; attempt <= 60; attempt++)); do
    if ! active_ops=$(gcloud container operations list \
        --project="${PROJECT_ID}" \
        --location="${REGION}" \
        --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME}(/|$)\"" \
        --format="value(name)" 2>/dev/null); then
      echo "  Warning: failed to list GKE operations (attempt ${attempt}/60), retrying in 15s..." >&2
      sleep 15
      continue
    fi
    if [ -z "${active_ops}" ]; then
      echo "No active GKE operations on ${CLUSTER_NAME}."
      return 0
    fi
    echo "  Active operation(s): ${active_ops//$'\n'/, } (attempt ${attempt}/60), waiting 15s..."
    sleep 15
  done
  echo "  Warning: timed out waiting for GKE operations on ${CLUSTER_NAME} to finish." >&2
}

wait_for_leader_pod() {
  local attempt
  echo "Waiting for the leader pod to be Ready..."
  for ((attempt = 1; attempt <= 5; attempt++)); do
    if kubectl wait --for=condition=Ready --timeout=120s "pod/${LEADER_POD}"; then
      return 0
    fi
    if [ "${attempt}" -lt 5 ]; then
      echo "  Leader pod readiness check failed (attempt ${attempt}/5), retrying in 15s..." >&2
      wait_for_gke_operations
      sleep 15
    fi
  done
  echo "Error: leader pod ${LEADER_POD} is not Ready." >&2
  kubectl describe pod "${LEADER_POD}" || true
  exit 1
}

# If kubectl exec disconnects mid-run (e.g. WebSocket close 1006), the remote
# vllm bench serve process continues running inside the container until it
# finishes. Wait for it to exit so a retry does not overlap against localhost:8000.
wait_for_previous_benchmark_to_finish() {
  local attempt proc_state
  for ((attempt = 1; attempt <= 30; attempt++)); do
    proc_state=$(kubectl exec -c vllm-leader "${LEADER_POD}" -- python3 -c '
import glob, os
me = os.getpid()
for p in glob.glob("/proc/[0-9]*/cmdline"):
  try:
    pid = int(p.split("/")[2])
    if pid == me:
      continue
    args = open(p, "rb").read().split(b"\x00")
  except OSError:
    continue
  if any(b"vllm" in a for a in args) and b"bench" in args and b"serve" in args:
    print("RUNNING")
    raise SystemExit(0)
print("IDLE")
' 2>/dev/null) || proc_state="ERROR"

    if [ "${proc_state}" = "IDLE" ]; then
      return 0
    fi
    if [ "${proc_state}" = "RUNNING" ]; then
      echo "  Previous vllm bench serve process is still running in ${LEADER_POD} (attempt ${attempt}/30), waiting 10s..." >&2
    else
      echo "  Unable to inspect ${LEADER_POD} processes (attempt ${attempt}/30), waiting 10s..." >&2
    fi
    sleep 10
  done
  echo "  Warning: timed out waiting for previous vllm bench serve process in ${LEADER_POD} to finish." >&2
}

COMPLETED=0
BENCHMARK_PASSED=false

for ((attempt = 1; attempt <= MAX_BENCHMARK_ATTEMPTS; attempt++)); do
  wait_for_gke_operations
  wait_for_leader_pod

  echo "Running benchmark inside the leader pod (attempt ${attempt}/${MAX_BENCHMARK_ATTEMPTS})..."
  : > "${BENCHMARK_LOG}"
  EXEC_RC=0
  {
# [START hypercomputer_tpu_infer_gemma4_26b_benchmark_run]
kubectl exec vllm-tpu-gemma4-26b-0 -- vllm bench serve \
  --backend openai-chat \
  --endpoint /v1/chat/completions \
  --model google/gemma-4-26B-A4B-it \
  --host localhost \
  --port 8000 \
  --dataset-name random \
  --num-prompts 250 \
  --random-input-len 1024 \
  --random-output-len 1024 \
  --max-concurrency 128
# [END hypercomputer_tpu_infer_gemma4_26b_benchmark_run]
  } 2>&1 | tee "${BENCHMARK_LOG}" || EXEC_RC=$?

  COMPLETED=$(awk -F: '/^Successful requests:/ {gsub(/[^0-9]/, "", $2); v=$2} END {print v+0}' "${BENCHMARK_LOG}")
  if [ "${EXEC_RC}" -eq 0 ] && [ "${COMPLETED}" -eq "${NUM_PROMPTS}" ]; then
    BENCHMARK_PASSED=true
    break
  fi
  if [ "${EXEC_RC}" -eq 0 ]; then
    echo "Benchmark completed but only ${COMPLETED}/${NUM_PROMPTS} requests succeeded." >&2
    exit 1
  fi

  echo "Warning: benchmark attempt ${attempt}/${MAX_BENCHMARK_ATTEMPTS} failed (exit=${EXEC_RC}, completed=${COMPLETED}/${NUM_PROMPTS})." >&2
  if [ "${attempt}" -lt "${MAX_BENCHMARK_ATTEMPTS}" ]; then
    echo "Waiting for GKE operations and any previous benchmark process before retrying..." >&2
    wait_for_gke_operations
    wait_for_previous_benchmark_to_finish
    sleep 15
  fi
done

if [ "${BENCHMARK_PASSED}" != "true" ]; then
  echo "Benchmark failed after ${MAX_BENCHMARK_ATTEMPTS} attempts: only ${COMPLETED}/${NUM_PROMPTS} requests completed." >&2
  exit 1
fi
echo "Benchmark succeeded: ${COMPLETED}/${NUM_PROMPTS} requests completed."
