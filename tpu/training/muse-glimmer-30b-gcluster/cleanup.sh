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
  # [START hypercomputer_tpu_train_muse_glimmer_30b_delete_jobs]
  kubectl delete jobset --all -A --ignore-not-found --wait=true --timeout=60s
  kubectl delete workload --all -A --ignore-not-found --wait=true --timeout=60s
  kubectl delete localqueue --all -A --ignore-not-found --wait=true --timeout=60s
  kubectl delete clusterqueue --all --ignore-not-found --wait=true --timeout=60s
  kubectl delete resourceflavor --all --ignore-not-found --wait=true --timeout=60s
  # [END hypercomputer_tpu_train_muse_glimmer_30b_delete_jobs]
else
  echo "Cluster ${CLUSTER_NAME} not reachable. Skipping Kubernetes resource deletion."
fi

echo "[$(date)] ==================== Discovering cluster metadata... ===================="
# Discover the unique cluster hash to target cluster-specific ANP resources.
CLUSTER_HASH=""
CLUSTER_ID=$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --format="value(id)" 2>/dev/null || true)
if [ -n "${CLUSTER_ID}" ]; then
  CLUSTER_HASH="${CLUSTER_ID:0:8}"
fi

cleanup_anp_firewalls() {
  if [ -n "${CLUSTER_HASH}" ]; then
    local rules
    rules=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
      --filter="network ~ gke-anp-${CLUSTER_HASH} OR name ~ ${CLUSTER_HASH}" \
      --format="value(name)" 2>/dev/null || true)
    if [ -n "${rules}" ]; then
      echo "Deleting ANP and cluster firewall rules for ${CLUSTER_HASH}..."
      echo "${rules}" | xargs -r gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
    fi
  fi
}

cleanup_anp_firewalls

echo "[$(date)] ==================== Destroying the cluster... ===================="
destroy_failed=false
ctk_dir=""
if [ -x ./gcluster ] && [ -d "${CLUSTER_NAME}" ]; then
  ctk_dir="."
elif [ -n "${WORK_DIR:-}" ] && [ -x "${WORK_DIR}/cluster-toolkit/gcluster" ] && [ -d "${WORK_DIR}/cluster-toolkit/${CLUSTER_NAME}" ]; then
  ctk_dir="${WORK_DIR}/cluster-toolkit"
fi
if [ -n "${ctk_dir}" ]; then
  orig_dir="${PWD}"
  if cd "${ctk_dir}"; then
    # [START hypercomputer_tpu_train_muse_glimmer_30b_destroy_cluster]
    ./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve --download-dependencies
    # [END hypercomputer_tpu_train_muse_glimmer_30b_destroy_cluster]
    destroy_rc=$?
    if [ "${destroy_rc}" -ne 0 ]; then
      destroy_failed=true
      echo "Error: gcluster destroy failed. Keeping the Terraform state and deployment files so that you can rerun it." >&2
    fi
    cd "${orig_dir}" || true
  else
    destroy_failed=true
    echo "Error: failed to enter ${ctk_dir}." >&2
  fi
elif gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
     gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  destroy_failed=true
  echo "Error: Cluster Toolkit binary or deployment directory not found, but cluster or network resources for ${CLUSTER_NAME} still exist. Running fallback deletion and keeping gs://${TF_STATE_BUCKET}." >&2
else
  echo "Cluster Toolkit binary or deployment directory not found and no live cluster or network detected. Skipping gcluster destroy."
fi

# Fallback: force delete the GKE cluster if gcluster or Terraform failed to destroy it.
if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" &>/dev/null; then
  echo "Cluster still exists after gcluster destroy. Force deleting the GKE cluster..."
  cleanup_anp_firewalls
  if ! gcloud container clusters delete "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --quiet; then
    destroy_failed=true
    echo "Warning: failed to delete GKE cluster ${CLUSTER_NAME}." >&2
  fi
fi

# Fallback: clean up remaining ANP networks for this cluster hash.
if [ -n "${CLUSTER_HASH}" ]; then
  cleanup_anp_firewalls
  anp_nets=$(gcloud compute networks list --project="${PROJECT_ID}" \
    --filter="name ~ gke-anp-${CLUSTER_HASH}" \
    --format="value(name)" 2>/dev/null || true)
  if [ -n "${anp_nets}" ]; then
    echo "Cleaning up dangling ANP networks for cluster hash ${CLUSTER_HASH}..."
    echo "${anp_nets}" | xargs -r gcloud compute networks delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
fi

# Fallback: clean up a dangling router, NAT, subnet, NAT IP addresses, and VPC network.
if gcloud compute routers describe "${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" &>/dev/null; then
  echo "Cleaning up dangling router and NAT..."
  gcloud compute routers nats delete "cloud-nat-${REGION}" --router="${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  gcloud compute routers delete "${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

if gcloud compute networks subnets describe "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT_ID}" &>/dev/null; then
  echo "Cleaning up dangling subnet..."
  gcloud compute networks subnets delete "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

ips=$(gcloud compute addresses list --project="${PROJECT_ID}" --filter="name ~ ${CLUSTER_NAME}-net-0-nat-ips" --format="value(name)" --regions="${REGION}" 2>/dev/null || true)
if [ -n "${ips}" ]; then
  echo "Deleting dangling NAT IP addresses..."
  echo "${ips}" | xargs -r gcloud compute addresses delete --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

if gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" &>/dev/null; then
  echo "Cleaning up dangling firewall rules and VPC network..."
  fw_rules=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" --filter="network:${CLUSTER_NAME}-net-0" --format="value(name)" 2>/dev/null || true)
  if [ -n "${fw_rules}" ]; then
    echo "${fw_rules}" | xargs -r gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
  gcloud compute networks delete "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

echo "[$(date)] ==================== Verifying that cluster resources are deleted... ===================="
# [START hypercomputer_tpu_train_muse_glimmer_30b_verify_cleanup]
gcloud container clusters list --project="${PROJECT_ID:?}" --filter="name=${CLUSTER_NAME:?}"
gcloud compute networks list --project="${PROJECT_ID:?}" --filter="name:${CLUSTER_NAME:?}*"
gcloud compute addresses list --project="${PROJECT_ID:?}" --filter="name:${CLUSTER_NAME:?}*"
# [END hypercomputer_tpu_train_muse_glimmer_30b_verify_cleanup]

if [ "${destroy_failed}" = false ]; then
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
     gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    destroy_failed=true
    echo "Error: cluster or network resources for ${CLUSTER_NAME} still exist. Keeping gs://${TF_STATE_BUCKET}." >&2
  fi
fi

echo "[$(date)] ==================== Deleting buckets and the Artifact Registry repository... ===================="
delete_failed=false
buckets=("${BUCKET_NAME:-}")
# The Terraform state bucket is deleted only after the cluster is destroyed.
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
  if ! gcloud artifacts repositories delete "$AR_REPO" --location "$REGION" --project "$PROJECT_ID" --quiet; then
    delete_failed=true
    echo "Warning: failed to delete ${AR_REPO}" >&2
  fi
fi

echo "[$(date)] ==================== Removing local files... ===================="
rm -rf examples community torchtitan gke-tpu-v6e.yaml
if [ "${destroy_failed}" = false ]; then
  rm -rf .ghpc "${CLUSTER_NAME}" gcluster "${CLUSTER_NAME}-deployment.yaml"
fi

if [ "${destroy_failed}" = true ] || [ "${delete_failed}" = true ]; then
  echo "[$(date)] ==================== Cleanup incomplete: see errors above. ====================" >&2
  exit 1
fi

echo "[$(date)] ==================== Resources cleaned up. ===================="
