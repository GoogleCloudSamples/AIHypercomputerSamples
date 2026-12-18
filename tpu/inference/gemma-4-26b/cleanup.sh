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

set -uo pipefail
ERR=0

# [START hypercomputer_tpu_infer_gemma4_26b_deploy_cleanup]
kubectl delete lws vllm-tpu-gemma4-26b --ignore-not-found
kubectl delete service vllm-service --ignore-not-found
kubectl delete secret hf-secret --ignore-not-found
# [END hypercomputer_tpu_infer_gemma4_26b_deploy_cleanup]

: "${PROJECT_ID:?}" "${REGION:?}" "${CLUSTER_NAME:?}"
CLUSTER_EXISTS=true
if ! DESC_ERR=$(gcloud container clusters describe "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT_ID:?}" 2>&1 >/dev/null); then
  if printf '%s\n' "${DESC_ERR}" | grep -iE "not[_ ]found|code=404" >/dev/null; then
    CLUSTER_EXISTS=false
  else
    echo "Warning: could not verify cluster ${CLUSTER_NAME}: ${DESC_ERR}" >&2
  fi
fi

if [ "${CLUSTER_EXISTS}" = "true" ]; then
  # GKE may run internal operations (e.g. RESIZE_CLUSTER) on the cluster.
  # Deleting the cluster while such an operation is running fails with
  # "Cluster is running incompatible operation". Wait for them to finish.
  echo "Waiting for in-progress GKE operations on ${CLUSTER_NAME} to finish..."
  OPS_DONE=false
  for attempt in $(seq 1 80); do
    if ! ACTIVE_OPS=$(gcloud container operations list \
        --project="${PROJECT_ID}" \
        --location="${REGION}" \
        --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME}(/|$)\"" \
        --format="value(name)" 2>/dev/null); then
      echo "  Warning: failed to list GKE operations (attempt ${attempt}/80), retrying in 15s..."
      sleep 15
      continue
    fi
    if [ -z "${ACTIVE_OPS}" ]; then
      echo "No active GKE operations on ${CLUSTER_NAME}."
      OPS_DONE=true
      break
    fi
    echo "  Active operation(s): ${ACTIVE_OPS//$'\n'/, } (attempt ${attempt}/80), waiting 15s..."
    sleep 15
  done
  if [ "${OPS_DONE}" != "true" ]; then
    echo "Error: timed out waiting for in-progress GKE operations on ${CLUSTER_NAME}." >&2
    ERR=1
  fi

# [START hypercomputer_tpu_infer_gemma4_26b_cluster_cleanup]
gcloud container clusters delete "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT_ID:?}" \
    --quiet
# [END hypercomputer_tpu_infer_gemma4_26b_cluster_cleanup]
  [ "$?" -eq 0 ] || ERR=1
fi

if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  ERR=1
fi
exit "${ERR}"
