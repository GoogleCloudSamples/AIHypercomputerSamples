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

set -uo pipefail

echo "[$(date)] ==================== Deleting jobs and Kueue queues... ===================="
if gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --location "${REGION:?}" --project "${PROJECT_ID:?}" >/dev/null 2>&1; then
  # [START hypercomputer_tpu_train_qwen3_30b_a3b_delete_jobs]
  kubectl delete jobset --all -A --ignore-not-found --wait=true --timeout=60s
  kubectl delete workload --all -A --ignore-not-found --wait=true --timeout=60s
  kubectl delete localqueue --all -A --ignore-not-found --wait=true --timeout=60s
  kubectl delete clusterqueue --all --ignore-not-found --wait=true --timeout=60s
  kubectl delete resourceflavor --all --ignore-not-found --wait=true --timeout=60s
  # [END hypercomputer_tpu_train_qwen3_30b_a3b_delete_jobs]
else
  echo "Cluster ${CLUSTER_NAME} not reachable. Skipping Kubernetes resource deletion."
fi

echo "[$(date)] ==================== Discovering cluster metadata... ===================="
# Discover the unique cluster hash to target cluster-specific ANP resources
CLUSTER_HASH=""
CLUSTER_ID=$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --format="value(id)" 2>/dev/null || true)
if [ -n "${CLUSTER_ID}" ]; then
  CLUSTER_HASH="${CLUSTER_ID:0:8}"
fi

if [ -n "${CLUSTER_HASH}" ]; then
  rules=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
    --filter="network ~ gke-anp-${CLUSTER_HASH} OR name ~ ${CLUSTER_HASH}" \
    --format="value(name)" 2>/dev/null || true)
  if [ -n "${rules}" ]; then
    echo "Deleting ANP and cluster firewall rules for ${CLUSTER_HASH}..."
    echo "${rules}" | xargs -r gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
fi

echo "[$(date)] ==================== Destroying the cluster... ===================="
destroy_failed=false
ctk_dir=""
if [ -x ./gcluster ] && [ -d "${CLUSTER_NAME}" ]; then
  if ! ./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve --download-dependencies; then
    destroy_failed=true
    echo "Error: gcluster destroy failed. Keeping the Terraform state and deployment files so that you can rerun it." >&2
  fi
elif gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
     gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  destroy_failed=true
  echo "Error: Cluster Toolkit binary or deployment directory not found, but cluster or network resources for ${CLUSTER_NAME} still exist. Keeping gs://${TF_STATE_BUCKET}." >&2
else
  echo "Cluster Toolkit binary or deployment directory not found and no live cluster or network detected. Skipping gcluster destroy."
fi

echo "[$(date)] ==================== Verifying that cluster resources are deleted... ===================="
# [START hypercomputer_tpu_train_qwen3_30b_a3b_verify_cleanup]
gcloud container clusters list --project="${PROJECT_ID:?}" --filter="name=${CLUSTER_NAME:?}"
gcloud compute networks list --project="${PROJECT_ID:?}" --filter="name:${CLUSTER_NAME:?}*"
gcloud compute addresses list --project="${PROJECT_ID:?}" --filter="name:${CLUSTER_NAME:?}*"
gcloud compute reservations describe "${RESERVATION_NAME:?}" \
  --zone="${ZONE:?}" --project="${PROJECT_ID:?}" \
  --format='yaml(name,status,aggregateReservation)'
# [END hypercomputer_tpu_train_qwen3_30b_a3b_verify_cleanup]

if [ "${destroy_failed}" = false ]; then
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
     gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    destroy_failed=true
    echo "Error: cluster or network resources for ${CLUSTER_NAME} still exist after gcluster destroy. Keeping gs://${TF_STATE_BUCKET}." >&2
  fi
fi

echo "[$(date)] ==================== Deleting buckets and the Artifact Registry repository... ===================="
delete_failed=false
buckets=("${BUCKET_NAME:-}")
# Keep the Terraform state bucket if gcluster destroy failed
if [ "${destroy_failed}" = false ]; then
  buckets+=("${TF_STATE_BUCKET:-}")
fi
for bucket in "${buckets[@]}"; do
  if [ -n "${bucket}" ] && [[ "${bucket}" != YOUR_* ]] && gcloud storage buckets describe "gs://${bucket}" &>/dev/null; then
    echo "Deleting Cloud Storage bucket gs://${bucket}..."
    if ! gcloud storage rm -r "gs://${bucket}"; then
      delete_failed=true
      echo "Warning: failed to delete gs://${bucket}" >&2
    fi
  fi
done

if [ -n "${AR_REPO:-}" ] && [[ "${AR_REPO}" != YOUR_* ]] && gcloud artifacts repositories describe "${AR_REPO}" --location "${REGION}" --project "${PROJECT_ID}" &>/dev/null; then
  echo "Deleting Artifact Registry repository ${AR_REPO}..."
  if ! gcloud artifacts repositories delete "${AR_REPO}" --location "${REGION}" --project "${PROJECT_ID}" --quiet; then
    delete_failed=true
    echo "Warning: failed to delete ${AR_REPO}" >&2
  fi
fi

echo "[$(date)] ==================== Removing local files... ===================="
rm -rf examples community torchtitan gke-tpu-v6e.yaml "${WORK_DIR:?}/qwen3-tokenizer"
# Keep the Cluster Toolkit binary and deployment files if gcluster destroy failed
if [ "${destroy_failed}" = false ]; then
  rm -rf .ghpc "${CLUSTER_NAME}" gcluster "${CLUSTER_NAME}-deployment.yaml"
fi

if [ "${destroy_failed}" = true ] || [ "${delete_failed}" = true ]; then
  echo "[$(date)] ==================== Cleanup incomplete: see errors above. ====================" >&2
  exit 1
fi

echo "[$(date)] ==================== Resources cleaned up ===================="
