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


# CI-only fallback teardown script (not included in user-facing documentation;
# tutorial Clean up uses docs_snippets.sh, which gates all follow-up deletions
# on gcluster destroy success).
set -uo pipefail
ERR=0

if [ -z "${PROJECT:-}" ] || [ -z "${REGION:-}" ] || [ -z "${ZONE:-}" ] || [ -z "${CLUSTER_NAME:-}" ]; then
  echo "Error: PROJECT, REGION, ZONE, and CLUSTER_NAME must be set." >&2
  exit 1
fi
if [ "$(printf '%s%s%s' "${PROJECT}" "${REGION}" "${ZONE}" | LC_ALL=C tr -cd '\n\r' | wc -c)" -ne 0 ]; then
  echo "Error: PROJECT, REGION, and ZONE must not contain newlines; refusing to run cleanup." >&2
  exit 1
fi
if [ "${#CLUSTER_NAME}" -gt 40 ] \
  || [ "$(printf '%s' "${CLUSTER_NAME}" | LC_ALL=C tr -d 'a-z0-9-' | wc -c)" -ne 0 ]; then
  echo "Error: invalid CLUSTER_NAME '${CLUSTER_NAME}'; refusing to run cleanup." >&2
  exit 1
fi
case "${CLUSTER_NAME}" in
  [0-9]*|-*|*-)
    echo "Error: invalid CLUSTER_NAME '${CLUSTER_NAME}'; refusing to run cleanup." >&2
    exit 1
    ;;
esac

echo "[$(date)] ==================== Discovering Cluster Metadata ===================="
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
  local filter="network~/${CLUSTER_NAME:?}-net-0$"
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

# Pre-emptively clean up VPC/ANP firewall rules (including gceenforcer-enforcer rules outside Terraform state)
cleanup_extra_firewalls

echo "[$(date)] ==================== Destroying Cluster... ===================="
if [ -x "./gcluster" ] && [ -d "${CLUSTER_NAME:?}" ]; then
  ./gcluster destroy "${CLUSTER_NAME}" --robust --auto-approve || true
fi

# Fallback: force delete GKE cluster via gcloud if gcluster/Terraform failed to destroy it
for loc in "${ZONE}" "${REGION}"; do
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${loc}" --project="${PROJECT}" &>/dev/null; then
    echo "Cluster still exists in ${loc} after gcluster destroy. Cleaning up firewall rules and force deleting GKE cluster via gcloud..."
    cleanup_extra_firewalls
    gcloud container clusters delete "${CLUSTER_NAME}" --location="${loc}" --project="${PROJECT}" --quiet || ERR=1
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
  subnet_ok=0
  for _ in 1 2 3 4 5 6; do
    if gcloud compute networks subnets delete "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT}" --quiet; then subnet_ok=1; break; fi
    sleep 10
  done
  [ "${subnet_ok}" -eq 1 ] || ERR=1
fi

# Fallback: clean up dangling NAT static IP addresses
ips=$(gcloud compute addresses list --project="${PROJECT}" --filter="name ~ ${CLUSTER_NAME}-net-0-nat-ips" --format="value(name)" --regions="${REGION}" 2>/dev/null || true)
if [ -n "$ips" ]; then
  echo "Deleting dangling NAT IP addresses..."
  echo "$ips" | xargs -r gcloud compute addresses delete --region="${REGION}" --project="${PROJECT}" --quiet 2>/dev/null || true
fi

if gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT}" &>/dev/null; then
  echo "Cleaning up dangling firewall rules and VPC network..."
  cleanup_extra_firewalls
  vpc_ok=0
  for _ in 1 2 3 4 5 6; do
    if gcloud compute networks delete "${CLUSTER_NAME}-net-0" --project="${PROJECT}" --quiet; then vpc_ok=1; break; fi
    sleep 10
  done
  [ "${vpc_ok}" -eq 1 ] || ERR=1
fi

echo "[$(date)] ==================== Cleaning up dangling Service Accounts... ===================="
WL_SA="${CLUSTER_NAME}-gke-wl-sa@${PROJECT}.iam.gserviceaccount.com"
if gcloud iam service-accounts describe "${WL_SA}" --project="${PROJECT}" &>/dev/null; then
  echo "Deleting dangling workload service account ${WL_SA}..."
  gcloud iam service-accounts delete "${WL_SA}" --project="${PROJECT}" --quiet || ERR=1
fi

NP_SA="${CLUSTER_NAME}-gke-np-sa@${PROJECT}.iam.gserviceaccount.com"
if gcloud iam service-accounts describe "${NP_SA}" --project="${PROJECT}" &>/dev/null; then
  echo "Deleting dangling node pool service account ${NP_SA}..."
  gcloud iam service-accounts delete "${NP_SA}" --project="${PROJECT}" --quiet || ERR=1
fi

echo "[$(date)] ==================== Deleting storage and artifacts... ===================="
if all_buckets="$(gcloud storage buckets list --project="${PROJECT}" --format="value(name)")"; then
  case "${GCS_BUCKET:-}" in
    ""|YOUR_*) ;;
    *)
      _b_rc=0
      grep -Fxq -- "${GCS_BUCKET}" <<EOF || _b_rc=$?
${all_buckets}
EOF
      if [ "${_b_rc}" -eq 0 ]; then
        echo "Deleting Cloud Storage bucket gs://${GCS_BUCKET}..."
        gcloud storage rm -r "gs://${GCS_BUCKET}" || ERR=1
      elif [ "${_b_rc}" -gt 1 ]; then
        ERR=1
      fi
      ;;
  esac
  _ctk_rc=0
  buckets="$(LC_ALL=C grep -E "^(training-data|checkpoint-data)-${CLUSTER_NAME}-[0-9a-f]{8}$" <<EOF
${all_buckets}
EOF
)" || _ctk_rc=$?
  if [ "${_ctk_rc}" -eq 0 ] && [ -n "${buckets}" ]; then
    while IFS= read -r bucket; do
      if [ -z "${bucket}" ] || [ "${bucket}" = "${GCS_BUCKET:-}" ]; then
        continue
      fi
      echo "Deleting Cloud Storage bucket gs://${bucket}..."
      gcloud storage rm -r "gs://${bucket}" || ERR=1
    done <<EOF
${buckets}
EOF
  elif [ "${_ctk_rc}" -gt 1 ]; then
    ERR=1
  fi
else
  ERR=1
fi

CLUSTER_REMAINS=0
if cluster_list="$(gcloud container clusters list --project="${PROJECT}" --filter="name=${CLUSTER_NAME}" --format="value(name)")"; then
  _cl_rc=0
  grep -Fxq -- "${CLUSTER_NAME}" <<EOF || _cl_rc=$?
${cluster_list}
EOF
  if [ "${_cl_rc}" -eq 0 ]; then
    CLUSTER_REMAINS=1
    echo "WARNING: Cluster ${CLUSTER_NAME} still exists; preserving ./${CLUSTER_NAME} and .ghpc." >&2
  elif [ "${_cl_rc}" -gt 1 ]; then
    CLUSTER_REMAINS=1
    ERR=1
    echo "WARNING: Failed to verify cluster status for ${CLUSTER_NAME}; preserving ./${CLUSTER_NAME} and .ghpc." >&2
  fi
else
  CLUSTER_REMAINS=1
  ERR=1
  echo "WARNING: Failed to list clusters in ${PROJECT}; preserving ./${CLUSTER_NAME} and .ghpc." >&2
fi
if [ "${CLUSTER_REMAINS}" -eq 0 ]; then
  rm -rf .ghpc "${CLUSTER_NAME}" gcluster examples community cluster-toolkit gke-templates gcluster_bundle_linux_amd64.tgz .run_name
else
  ERR=1
fi
echo "[$(date)] ==================== Resources cleaned up (exit=${ERR}). ===================="
exit "${ERR}"
