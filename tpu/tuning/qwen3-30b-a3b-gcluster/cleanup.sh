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

if [ -z "${PROJECT:-}" ] || [ -z "${CLUSTER_NAME:-}" ] || [ -z "${REGION:-}" ] || [ -z "${ZONE:-}" ]; then
  if [ -f "${HOME}/.config/aihypercomputer/pt-cuj-003-qwen.env" ]; then
    # shellcheck disable=SC1090
    . "${HOME}/.config/aihypercomputer/pt-cuj-003-qwen.env"
  fi
fi

for _req in PROJECT REGION ZONE CLUSTER_NAME; do
  _val="$(printenv "${_req}" 2>/dev/null || true)"
  case "${_val}" in
    ""|YOUR_*)
      echo "ERROR: ${_req} is unset or still a placeholder. Export ${_req} (or source 0_env.sh) before running cleanup." >&2
      exit 1
      ;;
  esac
done

echo "[$(date)] ==================== Discovering Cluster Metadata ===================="
# Remove Kubernetes secret if the cluster is still reachable
kubectl delete secret hf-secret --ignore-not-found 2>/dev/null || true

# Discover the unique cluster hash to safely target cluster-specific ANP resources
CLUSTER_HASH=""
for loc in "${ZONE}" "${REGION}"; do
  CLUSTER_ID=$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${loc}" --project="${PROJECT}" --format="value(id)" 2>/dev/null || true)
  if [ -n "${CLUSTER_ID}" ]; then
    CLUSTER_HASH="${CLUSTER_ID:0:8}"
    break
  fi
done

if [ -z "${CLUSTER_HASH}" ] && [ -f "${CLUSTER_NAME}/primary/terraform.tfstate" ]; then
  CLUSTER_HASH=$(grep -o 'gke-anp-[a-f0-9]\{8\}' "${CLUSTER_NAME}/primary/terraform.tfstate" 2>/dev/null | head -1 | cut -d'-' -f3 || true)
fi

cleanup_extra_firewalls() {
  local filter="network:${CLUSTER_NAME}-net-0"
  if [ -n "${CLUSTER_HASH}" ]; then
    filter="${filter} OR network ~ gke-anp-${CLUSTER_HASH} OR name ~ ${CLUSTER_HASH}"
  fi
  local rules
  rules=$(gcloud compute firewall-rules list --project="${PROJECT}" \
    --filter="${filter}" \
    --format="value(name)" 2>/dev/null || true)
  if [ -n "${rules}" ]; then
    echo "Deleting VPC/ANP firewall rules (including org-enforced rules) for ${CLUSTER_NAME}..."
    echo "${rules}" | xargs -r gcloud compute firewall-rules delete --project="${PROJECT}" --quiet 2>/dev/null || true
  fi
}

# Pre-emptively clean up VPC/ANP firewall rules (including org-enforced rules outside Terraform state)
cleanup_extra_firewalls

echo "[$(date)] ==================== Destroying Cluster... ===================="
if [ -x "./gcluster" ] && [ -d "${CLUSTER_NAME}" ]; then
  ./gcluster destroy "${CLUSTER_NAME}" --robust --auto-approve || true
fi

# Fallback: force delete GKE cluster via gcloud if gcluster/Terraform failed to destroy it
for loc in "${ZONE}" "${REGION}"; do
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${loc}" --project="${PROJECT}" &>/dev/null; then
    echo "Cluster still exists in ${loc} after gcluster destroy. Cleaning up firewall rules and force deleting GKE cluster via gcloud..."
    cleanup_extra_firewalls
    gcloud container clusters delete "${CLUSTER_NAME}" --location="${loc}" --project="${PROJECT}" --quiet || true
  fi
done

# Fallback: clean up any remaining ANP networks for this cluster hash
if [ -n "${CLUSTER_HASH}" ]; then
  cleanup_extra_firewalls
  anp_nets=$(gcloud compute networks list --project="${PROJECT}" \
    --filter="name ~ gke-anp-${CLUSTER_HASH}" \
    --format="value(name)" 2>/dev/null || true)
  if [ -n "${anp_nets}" ]; then
    echo "Cleaning up dangling ANP networks for cluster hash ${CLUSTER_HASH}..."
    echo "${anp_nets}" | xargs -r gcloud compute networks delete --project="${PROJECT}" --quiet 2>/dev/null || true
  fi
fi

# Fallback: clean up dangling router, NAT, subnet, and VPC network if left behind
if gcloud compute routers describe "${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT}" &>/dev/null; then
  echo "Cleaning up dangling router and NAT..."
  gcloud compute routers nats delete "cloud-nat-${REGION}" --router="${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT}" --quiet 2>/dev/null || true
  gcloud compute routers delete "${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT}" --quiet 2>/dev/null || true
fi

if gcloud compute networks subnets describe "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT}" &>/dev/null; then
  echo "Cleaning up dangling subnet..."
  for _ in 1 2 3; do
    gcloud compute networks subnets delete "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT}" --quiet 2>/dev/null && break || sleep 5
  done
fi

# Fallback: clean up dangling NAT static IP addresses
ips=$(gcloud compute addresses list --project="${PROJECT}" --filter="name ~ ${CLUSTER_NAME}-net-0-nat-ips" --format="value(name)" --regions="${REGION}" 2>/dev/null || true)
if [ -n "${ips}" ]; then
  echo "Deleting dangling NAT IP addresses..."
  echo "${ips}" | xargs -r gcloud compute addresses delete --region="${REGION}" --project="${PROJECT}" --quiet 2>/dev/null || true
fi

for _ in 1 2 3; do
  if gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT}" &>/dev/null; then
    echo "Cleaning up dangling firewall rules and VPC network..."
    cleanup_extra_firewalls
    gcloud compute networks delete "${CLUSTER_NAME}-net-0" --project="${PROJECT}" --quiet 2>/dev/null && break || sleep 5
  else
    break
  fi
done

echo "[$(date)] ==================== Cleaning up dangling Service Accounts... ===================="
for sa in "${CLUSTER_NAME}-gke-wl-sa" "${CLUSTER_NAME}-gke-np-sa"; do
  SA_EMAIL="${sa}@${PROJECT}.iam.gserviceaccount.com"
  if gcloud iam service-accounts describe "${SA_EMAIL}" --project="${PROJECT}" &>/dev/null; then
    echo "Deleting dangling service account ${SA_EMAIL}..."
    gcloud iam service-accounts delete "${SA_EMAIL}" --project="${PROJECT}" --quiet || true
  fi
done

echo "[$(date)] ==================== Deleting storage and artifacts... ===================="
BUCKET_REGEX="^(training-data|checkpoint-data)-${CLUSTER_NAME}-"
case "${GCS_BUCKET:-}" in
  ""|YOUR_*) ;;
  *) BUCKET_REGEX="${BUCKET_REGEX}|^${GCS_BUCKET}$" ;;
esac

for bucket in $(gcloud storage buckets list --project="${PROJECT}" --format="value(name)" 2>/dev/null | grep -E "${BUCKET_REGEX}" || true); do
  echo "Deleting Cloud Storage bucket gs://${bucket}..."
  gcloud storage rm -r "gs://${bucket}" || echo "Warning: Failed to delete bucket gs://${bucket}"
done

# Guard Terraform state: only delete local deployment directory once cluster deletion is confirmed
CLUSTER_REMAINS=0
for loc in "${ZONE}" "${REGION}"; do
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${loc}" --project="${PROJECT}" &>/dev/null; then
    CLUSTER_REMAINS=1
    echo "WARNING: Cluster ${CLUSTER_NAME} still exists in ${loc}; preserving ./${CLUSTER_NAME} and .ghpc (Terraform state) for retry." >&2
  fi
done

if [ "${CLUSTER_REMAINS}" -eq 0 ]; then
  rm -rf .ghpc "${CLUSTER_NAME}" gcluster examples community gke-tpu-v6e-advanced.yaml gke-templates \
    gcluster_bundle_*.tgz \
    "${HOME}/.config/aihypercomputer/pt-cuj-003-qwen.env" \
    "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
  echo "[$(date)] ==================== Resources cleaned up. ===================="
else
  exit 1
fi
