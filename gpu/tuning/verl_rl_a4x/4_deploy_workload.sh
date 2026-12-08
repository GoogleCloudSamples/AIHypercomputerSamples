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

echo "Applying RDMA ResourceClaimTemplate and NVIDIA ComputeDomain..."
# [START hypercomputer_gpu_train_ray_verl_a4x_apply_compute_domain]
envsubst < "compute-domain-a4x.yaml" | kubectl apply -f -
# [END hypercomputer_gpu_train_ray_verl_a4x_apply_compute_domain]

echo "Applying A4X RayCluster..."
# [START hypercomputer_gpu_train_ray_verl_a4x_deploy_ray]
envsubst < "ray-cluster-a4x.yaml" | kubectl apply -f -
# [END hypercomputer_gpu_train_ray_verl_a4x_deploy_ray]

echo "RayCluster status:"
kubectl get raycluster -n "${NAMESPACE}" || true

HEAD_LABELS="ray.io/node-type=head,ray.io/cluster=gb200-ray-cluster"
WORKER_LABELS="ray.io/node-type=worker,ray.io/cluster=gb200-ray-cluster"

echo "Waiting for Ray head and GPU worker pods to be created..."
TIMEOUT=300
ELAPSED=0
until [ -n "$(kubectl get pods -l "${HEAD_LABELS}" -n "${NAMESPACE}" --no-headers 2>/dev/null)" ] && \
      [ "$(kubectl get pods -l "${WORKER_LABELS}" -n "${NAMESPACE}" --no-headers 2>/dev/null | wc -l)" -ge "${NUM_GPU_NODES}" ]; do
  if [ "${ELAPSED}" -ge "${TIMEOUT}" ]; then
    echo "Error: Timeout waiting for Ray head and worker pods to be created." >&2
    kubectl get pods -n "${NAMESPACE}" || true
    exit 1
  fi
  sleep 5
  ELAPSED=$((ELAPSED + 5))
done

if [[ -z "${WORKER_TIMEOUT:-}" || "${WORKER_TIMEOUT:-}" == "YOUR_WORKER_TIMEOUT" ]]; then
  WORKER_TIMEOUT="1320s"
  echo "WORKER_TIMEOUT is not set, using default value: ${WORKER_TIMEOUT}"
fi

echo "Waiting up to ${WORKER_TIMEOUT} for Ray head pod to become Ready..."
kubectl wait --for=condition=ready pod \
  -l "${HEAD_LABELS}" \
  -n "${NAMESPACE}" \
  --timeout="${WORKER_TIMEOUT}"

echo "Waiting up to ${WORKER_TIMEOUT} for Ray GPU worker pods to become Ready..."
if ! kubectl wait --for=condition=ready pod \
  -l "${WORKER_LABELS}" \
  -n "${NAMESPACE}" \
  --timeout="${WORKER_TIMEOUT}"; then
  echo "Error: Ray GPU worker pods failed to become ready within timeout." >&2
  kubectl describe pods -l "${WORKER_LABELS}" -n "${NAMESPACE}" || true
  kubectl get events -n "${NAMESPACE}" --sort-by='.metadata.creationTimestamp' || true
  exit 1
fi

echo "A4X RayCluster is ready (1 head pod and ${NUM_GPU_NODES} worker pods)."
