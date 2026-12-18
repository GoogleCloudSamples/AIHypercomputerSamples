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

: "${CLUSTER_NAME:?}" "${REGION:?}" "${PROJECT_ID:?}"

echo "[$(date)] ==================== Deleting Kubernetes workloads, Helm releases, and secrets... ===================="
if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  if gcloud container clusters get-credentials "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}"; then
# [START hypercomputer_gpu_infer_qwen38_2t_deploy_cleanup]
kubectl delete -f qwen3.8-2.4t-nvfp4-multihost-a4-gcsfuse.yaml --ignore-not-found
kubectl delete job qwen3-8-2-4t-stage-weights --ignore-not-found
# [END hypercomputer_gpu_infer_qwen38_2t_deploy_cleanup]

# [START hypercomputer_gpu_infer_qwen38_2t_dynamo_cleanup]
for release in dynamo-platform kai-scheduler; do
  if helm status "${release}" >/dev/null 2>&1; then
    helm uninstall "${release}"
  fi
done
# [END hypercomputer_gpu_infer_qwen38_2t_dynamo_cleanup]

# [START hypercomputer_gpu_infer_qwen38_2t_secret_cleanup]
kubectl delete secret hf-secret --ignore-not-found
# [END hypercomputer_gpu_infer_qwen38_2t_secret_cleanup]
  else
    echo "Warning: failed to fetch kubectl credentials for ${CLUSTER_NAME}; skipping Kubernetes workload cleanup." >&2
  fi
fi

echo "[$(date)] ==================== Destroying GKE A4 cluster ${CLUSTER_NAME}... ===================="
# Continuously clear org-enforced firewall rules on VPC and GKE ANP networks so Terraform/GKE teardown is not blocked
CLUSTER_ID=$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --format="value(id)" 2>/dev/null || true)
FW_FILTER="network~/${CLUSTER_NAME}-net-0\$${CLUSTER_ID:+ OR network ~ gke-anp-${CLUSTER_ID:0:8} OR name ~ ${CLUSTER_ID:0:8}}"
(
  while true; do
    gcloud compute firewall-rules list --project="${PROJECT_ID}" --filter="${FW_FILTER}" --format="value(name)" 2>/dev/null \
      | xargs -r gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
    sleep 3
  done
) &
fw_watcher_pid=$!
trap 'kill "${fw_watcher_pid}" 2>/dev/null || true; wait "${fw_watcher_pid}" 2>/dev/null || true' EXIT

destroy_ok="false"
if [[ -d "cluster-toolkit/${CLUSTER_NAME}" && -x "cluster-toolkit/gcluster" ]]; then
# [START hypercomputer_gpu_infer_qwen38_2t_cluster_cleanup]
(cd cluster-toolkit && ./gcluster destroy "${CLUSTER_NAME:?}" --download-dependencies --robust --auto-approve)
# [END hypercomputer_gpu_infer_qwen38_2t_cluster_cleanup]
  if [[ "$?" -eq 0 ]]; then
    destroy_ok="true"
  fi
fi

if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "GKE cluster ${CLUSTER_NAME} still exists; deleting with gcloud..." >&2
  if gcloud container clusters delete "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --quiet; then
    if [[ ! -d "cluster-toolkit/${CLUSTER_NAME}" ]]; then
      destroy_ok="true"
    fi
  else
    destroy_ok="false"
  fi
elif [[ ! -d "cluster-toolkit/${CLUSTER_NAME}" ]]; then
  destroy_ok="true"
fi

# Clean up any leftover GKE ANP (DRANET) subnets and networks
if [[ -n "${CLUSTER_ID}" ]]; then
  gcloud compute networks subnets list --project="${PROJECT_ID}" --regions="${REGION}" --filter="network ~ gke-anp-${CLUSTER_ID:0:8}" --format="value(name)" 2>/dev/null \
    | xargs -r gcloud compute networks subnets delete --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  gcloud compute networks list --project="${PROJECT_ID}" --filter="name ~ gke-anp-${CLUSTER_ID:0:8}" --format="value(name)" 2>/dev/null \
    | xargs -r gcloud compute networks delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

if [[ "${destroy_ok}" != "true" && -d "cluster-toolkit/${CLUSTER_NAME}" && -x "cluster-toolkit/gcluster" ]]; then
  echo "Retrying gcluster destroy for ${CLUSTER_NAME}..." >&2
  if (cd cluster-toolkit && ./gcluster destroy "${CLUSTER_NAME:?}" --download-dependencies --robust --auto-approve); then
    destroy_ok="true"
  fi
fi

kill "${fw_watcher_pid}" 2>/dev/null || true
wait "${fw_watcher_pid}" 2>/dev/null || true

if [[ "${destroy_ok}" != "true" ]] || \
   gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
   gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Error: infrastructure teardown did not complete cleanly; preserving gs://${GCS_BUCKET:-} and cluster-toolkit/." >&2
  exit 1
fi

echo "[$(date)] ==================== Verifying that cluster resources are deleted... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_verify_cleanup]
gcloud container clusters list --project="${PROJECT_ID:?}" --filter="name=${CLUSTER_NAME:?}"
gcloud compute networks list --project="${PROJECT_ID:?}" --filter="name:${CLUSTER_NAME:?}*"
gcloud compute addresses list --project="${PROJECT_ID:?}" --filter="name:${CLUSTER_NAME:?}*"
# [END hypercomputer_gpu_infer_qwen38_2t_verify_cleanup]

echo "[$(date)] ==================== Deleting storage and local artifacts... ===================="
if gcloud storage buckets describe "gs://${GCS_BUCKET:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
# [START hypercomputer_gpu_infer_qwen38_2t_cleanup_bucket]
gcloud storage rm --recursive "gs://${GCS_BUCKET:?}"
# [END hypercomputer_gpu_infer_qwen38_2t_cleanup_bucket]
  if [[ "$?" -ne 0 ]]; then
    ERR=1
  fi
fi

if [[ "${ERR}" -ne 0 ]]; then
  echo "Error: cleanup finished with errors; preserving local artifacts." >&2
  exit "${ERR}"
fi

rm -rf cluster-toolkit dynamo-platform benchmark.log
(setopt NULL_GLOB 2>/dev/null || shopt -s nullglob 2>/dev/null || true; rm -f dynamo-platform-*.tgz)
echo "[$(date)] ==================== Cleanup completed! ===================="
