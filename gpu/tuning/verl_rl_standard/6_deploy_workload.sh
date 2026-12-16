#!/bin/bash
#
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Prepare your environment) first.\n' >&2
    return 1
  fi
}

_aihc_require_env "pt-cuj-008-standard"

echo "Deploying RayCluster..."

# [START hypercomputer_gpu_train_ray_verl_std_deploy_ray]
if [[ "${GPU_TYPE:-}" == *"h200"* ]]; then
  export WORKER_CPU="${WORKER_CPU:-180}"
  export WORKER_MEMORY="${WORKER_MEMORY:-1900Gi}"
else
  export WORKER_CPU="${WORKER_CPU:-220}"
  export WORKER_MEMORY="${WORKER_MEMORY:-2800Gi}"
fi
envsubst '${KSA_NAME} ${GPU_TYPE} ${WORKER_CPU} ${WORKER_MEMORY}' < "ray-cluster-standard.yaml" | kubectl apply -n "${NAMESPACE}" -f -
echo "Waiting for Ray head and GPU worker Pods to pull images and become Ready (this takes ~2–5 minutes)..."
_wait_ray_pods_created() {
  local deadline=$((SECONDS + 300))
  until [ -n "$(kubectl get pods -l ray.io/cluster=b200-ray-cluster -n "${NAMESPACE}" --no-headers 2>/dev/null)" ]; do
    if [ "${SECONDS}" -ge "${deadline}" ]; then
      echo "Error: Timed out after 300s waiting for RayCluster Pods to be created." >&2
      kubectl describe raycluster b200-ray-cluster -n "${NAMESPACE}" >&2 || true
      kubectl get events -n "${NAMESPACE}" --sort-by='.metadata.creationTimestamp' | tail -n 20 >&2 || true
      return 1
    fi
    sleep 2
  done
}
_wait_ray_pods_created && \
  kubectl wait --for=condition=ready pod -l ray.io/cluster=b200-ray-cluster -n "${NAMESPACE}" --timeout=1200s
# [END hypercomputer_gpu_train_ray_verl_std_deploy_ray]

echo "Workload deployment initiated."

echo "Waiting for Ray GPU worker pods to be created by KubeRay Operator..."
MAX_RETRIES=60
RETRY_COUNT=0

# Wait until at least one worker pod appears in the K8s API
until kubectl get pods -n "${NAMESPACE}" -l "ray.io/cluster=b200-ray-cluster,ray.io/node-type=worker" 2>/dev/null | grep -qE "b200|ray|Running|Pending"; do
  RETRY_COUNT=$((RETRY_COUNT+1))
  if [ $RETRY_COUNT -ge $MAX_RETRIES ]; then
    echo "ERROR: Timeout waiting for Ray GPU worker pods to be created by Operator." >&2
    kubectl get rayclusters -n "${NAMESPACE}" >&2 || true
    exit 1
  fi
  echo "Pods not created yet, waiting 5s ($RETRY_COUNT/$MAX_RETRIES)..."
  sleep 5
done

WORKER_TIMEOUT="${WORKER_TIMEOUT:-1200s}"
WORKER_LABELS="ray.io/cluster=b200-ray-cluster,ray.io/node-type=worker"
echo "Ray GPU worker pods detected! Waiting up to ${WORKER_TIMEOUT} for Ready status..."
if ! kubectl wait --for=condition=ready pod \
  -l "${WORKER_LABELS}" \
  -n "${NAMESPACE}" \
  --timeout="${WORKER_TIMEOUT}"; then
  echo "Error: Ray GPU worker pods failed to become ready within timeout." >&2
  echo "Describing Ray GPU worker pods:" >&2
  kubectl describe pods \
    -l "${WORKER_LABELS}" \
    -n "${NAMESPACE}" >&2 || true
  echo "Fetching events sorted by creation timestamp:" >&2
  kubectl get events -n "${NAMESPACE}" --sort-by='.metadata.creationTimestamp' | tail -n 50 >&2 || true
  exit 1
fi
