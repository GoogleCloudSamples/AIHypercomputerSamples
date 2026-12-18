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

if [[ "${TPU_TYPE:-v7x}" != "v6e" && "${TPU_TYPE:-v7x}" != "v7x" ]]; then
  echo "Error: Unsupported TPU_TYPE '${TPU_TYPE}'. Expected 'v6e' or 'v7x'." >&2
  exit 1
fi

echo "[$(date)] ==================== Deleting Kubernetes workloads and secrets... ===================="
if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  if kubectl cluster-info >/dev/null 2>&1; then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_deploy_cleanup_v6]
    kubectl delete pod/qwen3-bench-8k1k deployment/vllm-qwen3 service/vllm-qwen3-service --ignore-not-found
    kubectl delete pvc/hd-claim-qwen3 --ignore-not-found --wait=false
    if ! kubectl get pvc hd-claim-qwen3 >/dev/null 2>&1 || kubectl wait --for=delete pvc/hd-claim-qwen3 --timeout=300s; then
      kubectl delete storageclass/hyperdisk-balanced-qwen3 --ignore-not-found
    fi
    kubectl delete secret/hf-secret --ignore-not-found
    # [END hypercomputer_tpu_infer_qwen3_5_397b_deploy_cleanup_v6]
    [ "$?" -eq 0 ] || ERR=1
    if kubectl get pvc hd-claim-qwen3 >/dev/null 2>&1; then
      echo "Warning: pvc/hd-claim-qwen3 still exists; inspect disks with: gcloud compute disks list --project=${PROJECT_ID:?} --zones=${ZONE:-<ZONE>}" >&2
      ERR=1
    fi
  fi
else
  if kubectl cluster-info >/dev/null 2>&1; then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_deploy_cleanup]
    kubectl delete pod/qwen3-5-bench-8k1k deployment/vllm-qwen3-5 service/vllm-qwen3-5-service --ignore-not-found
    kubectl delete pvc/hd-claim-qwen3-5 --ignore-not-found --wait=false
    if ! kubectl get pvc hd-claim-qwen3-5 >/dev/null 2>&1 || kubectl wait --for=delete pvc/hd-claim-qwen3-5 --timeout=300s; then
      kubectl delete storageclass/hyperdisk-balanced-qwen3-5 --ignore-not-found
    fi
    kubectl delete secret/hf-secret --ignore-not-found
    # [END hypercomputer_tpu_infer_qwen3_5_397b_deploy_cleanup]
    [ "$?" -eq 0 ] || ERR=1
    if kubectl get pvc hd-claim-qwen3-5 >/dev/null 2>&1; then
      echo "Warning: pvc/hd-claim-qwen3-5 still exists; inspect disks with: gcloud compute disks list --project=${PROJECT_ID:?} --zones=${ZONE:-<ZONE>}" >&2
      ERR=1
    fi
  fi
fi

echo "Waiting for any running GKE cluster operations to finish..."
OPS_DEADLINE=$((SECONDS + 1800))
while gcloud container operations list --project="${PROJECT_ID:?}" --location="${REGION:?}" --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME:?}(/|$)\"" --format="value(name)" 2>/dev/null | grep -q .; do
  if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
    echo "Error: timed out after 1800s waiting for running GKE operations." >&2
    ERR=1
    break
  fi
  sleep 10
done

echo "[$(date)] ==================== Deleting GKE TPU node pool and cluster... ===================="
if [[ "${TPU_TYPE:-v7x}" == "v6e" ]]; then
  if _desc=$(gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_cluster_cleanup]
    gcloud container node-pools delete "${NODE_POOL_NAME:?}" \
        --cluster="${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet

    gcloud container clusters delete "${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet
    # [END hypercomputer_tpu_infer_qwen3_5_397b_cluster_cleanup]
    [ "$?" -eq 0 ] || ERR=1
  elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
    printf '%s\n' "${_desc}" >&2
    ERR=1
  fi
else
  if _desc=$(gcloud container node-pools describe "${NODE_POOL_NAME:?}" --cluster="${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_nodepool_cleanup]
    gcloud container node-pools delete "${NODE_POOL_NAME:?}" \
        --cluster="${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet
    # [END hypercomputer_tpu_infer_qwen3_5_397b_nodepool_cleanup]
    [ "$?" -eq 0 ] || ERR=1
  elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
    printf '%s\n' "${_desc}" >&2
    ERR=1
  fi

  OPS_DEADLINE=$((SECONDS + 1800))
  while gcloud container operations list --project="${PROJECT_ID:?}" --location="${REGION:?}" --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME:?}(/|$)\"" --format="value(name)" 2>/dev/null | grep -q .; do
    if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
      echo "Error: timed out after 1800s waiting for running GKE operations." >&2
      ERR=1
      break
    fi
    sleep 10
  done

  if _desc=$(gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_cluster_only_cleanup]
    gcloud container clusters delete "${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet
    # [END hypercomputer_tpu_infer_qwen3_5_397b_cluster_only_cleanup]
    [ "$?" -eq 0 ] || ERR=1
  elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
    printf '%s\n' "${_desc}" >&2
    ERR=1
  fi
fi

if _desc=$(gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
  echo "Error: cluster ${CLUSTER_NAME} still exists after cleanup." >&2
  ERR=1
elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
  printf '%s\n' "${_desc}" >&2
  ERR=1
fi
exit "${ERR}"
