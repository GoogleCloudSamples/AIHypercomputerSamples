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

TPU_TYPE="${TPU_TYPE:-v7x}"

if [[ "${TPU_TYPE}" == "v7x" ]]; then
  WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME:?}-policy}"
elif [[ "${TPU_TYPE}" != "v6e" ]]; then
  echo "Error: Unsupported TPU_TYPE '${TPU_TYPE}'. Expected 'v6e' or 'v7x'." >&2
  exit 1
fi

echo "[$(date)] ==================== Deleting Kubernetes workloads and secrets... ===================="
if kubectl cluster-info >/dev/null 2>&1; then
  if [[ "${TPU_TYPE}" == "v6e" ]]; then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_deploy_cleanup_v6e]
    kubectl delete job/vllm-qwen3-30b-pd-disagg-v6e-tester job/download-qwen3 --ignore-not-found
    if kubectl get crd jobsets.jobset.x-k8s.io >/dev/null 2>&1; then
      kubectl delete jobset/vllm-qwen3-30b-pd-disagg-v6e --ignore-not-found
    fi
    kubectl delete secret/hf-secret --ignore-not-found
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_deploy_cleanup_v6e]
    [ "$?" -eq 0 ] || ERR=1
  else
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_deploy_cleanup]
    kubectl delete job/vllm-qwen3-5-397b-pd-disagg-v7x-tester job/download-qwen35 --ignore-not-found
    if kubectl get crd jobsets.jobset.x-k8s.io >/dev/null 2>&1; then
      kubectl delete jobset/vllm-qwen3-5-397b-pd-disagg-v7x --ignore-not-found
    fi
    kubectl delete secret/hf-secret --ignore-not-found
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_deploy_cleanup]
    [ "$?" -eq 0 ] || ERR=1
  fi
fi

echo "[$(date)] ==================== Deleting the GCS bucket... ===================="
if _desc=$(gcloud storage buckets describe "gs://${GCS_BUCKET:?}" --project="${PROJECT_ID:?}" 2>&1); then
  # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_bucket_cleanup]
  gcloud storage rm --recursive "gs://${GCS_BUCKET:?}" --project="${PROJECT_ID:?}" --quiet
  # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_bucket_cleanup]
  [ "$?" -eq 0 ] || ERR=1
elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
  printf '%s\n' "${_desc}" >&2
  ERR=1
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

echo "[$(date)] ==================== Deleting GKE TPU node pools, cluster, and workload policy... ===================="
if [[ "${TPU_TYPE}" == "v6e" ]]; then
  if _desc=$(gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_cleanup_v6e]
    for NODE_POOL_NAME in np-0 np-1; do
      if gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster="${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
        gcloud container node-pools delete "${NODE_POOL_NAME}" \
            --cluster="${CLUSTER_NAME:?}" \
            --location="${REGION:?}" \
            --project="${PROJECT_ID:?}" \
            --quiet
      fi
    done
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_cleanup_v6e]
    [ "$?" -eq 0 ] || ERR=1

    OPS_DEADLINE=$((SECONDS + 1800))
    while gcloud container operations list --project="${PROJECT_ID:?}" --location="${REGION:?}" --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME:?}(/|$)\"" --format="value(name)" 2>/dev/null | grep -q .; do
      if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
        echo "Error: timed out after 1800s waiting for running GKE operations." >&2
        ERR=1
        break
      fi
      sleep 10
    done

    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_cleanup_v6e]
    gcloud container clusters delete "${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_cleanup_v6e]
    [ "$?" -eq 0 ] || ERR=1
  elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
    printf '%s\n' "${_desc}" >&2
    ERR=1
  fi
else
  if _desc=$(gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_cleanup]
    for NODE_POOL_NAME in np-0 np-1; do
      if gcloud container node-pools describe "${NODE_POOL_NAME}" --cluster="${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
        gcloud container node-pools delete "${NODE_POOL_NAME}" \
            --cluster="${CLUSTER_NAME:?}" \
            --location="${REGION:?}" \
            --project="${PROJECT_ID:?}" \
            --quiet
      fi
    done
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_nodepool_cleanup]
    [ "$?" -eq 0 ] || ERR=1

    OPS_DEADLINE=$((SECONDS + 1800))
    while gcloud container operations list --project="${PROJECT_ID:?}" --location="${REGION:?}" --filter="status!=DONE AND targetLink~\"/clusters/${CLUSTER_NAME:?}(/|$)\"" --format="value(name)" 2>/dev/null | grep -q .; do
      if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
        echo "Error: timed out after 1800s waiting for running GKE operations." >&2
        ERR=1
        break
      fi
      sleep 10
    done

    # [START hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_cleanup]
    gcloud container clusters delete "${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet

    gcloud compute resource-policies delete "${WORKLOAD_POLICY_NAME:?}" \
        --region="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet
    # [END hypercomputer_tpu_infer_qwen3_5_397b_multihost_cluster_cleanup]
    [ "$?" -eq 0 ] || ERR=1
  elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
    printf '%s\n' "${_desc}" >&2
    ERR=1
  elif _desc=$(gcloud compute resource-policies describe "${WORKLOAD_POLICY_NAME:?}" --region="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    gcloud compute resource-policies delete "${WORKLOAD_POLICY_NAME:?}" \
        --region="${REGION:?}" \
        --project="${PROJECT_ID:?}" \
        --quiet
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

if [[ "${TPU_TYPE}" == "v7x" ]]; then
  if _desc=$(gcloud compute resource-policies describe "${WORKLOAD_POLICY_NAME:?}" --region="${REGION:?}" --project="${PROJECT_ID:?}" 2>&1); then
    echo "Error: workload policy ${WORKLOAD_POLICY_NAME} still exists after cleanup." >&2
    ERR=1
  elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
    printf '%s\n' "${_desc}" >&2
    ERR=1
  fi
fi

if _desc=$(gcloud storage buckets describe "gs://${GCS_BUCKET:?}" --project="${PROJECT_ID:?}" 2>&1); then
  echo "Error: bucket gs://${GCS_BUCKET} still exists after cleanup." >&2
  ERR=1
elif ! printf '%s\n' "${_desc}" | grep -qiE 'not.?found|404'; then
  printf '%s\n' "${_desc}" >&2
  ERR=1
fi

if [[ "${ERR}" -eq 0 ]]; then
  echo "[$(date)] ==================== Cleanup Complete. ===================="
else
  echo "[$(date)] ==================== Cleanup finished with errors. ====================" >&2
fi
exit "${ERR}"
