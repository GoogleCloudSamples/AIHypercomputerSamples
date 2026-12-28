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

echo "[$(date)] ==================== Deleting Kubernetes workloads, Helm releases, and secrets... ===================="
# [START hypercomputer_gpu_infer_llama3_405b_deploy_cleanup]
# [START_EXCLUDE silent]
if gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}"; then
if kubectl get crd dynamographdeployments.nvidia.com >/dev/null 2>&1; then
# [END_EXCLUDE]
kubectl delete dynamographdeployment llama3-405b-a4-disagg --ignore-not-found
# [START_EXCLUDE silent]
fi
# [END_EXCLUDE]
kubectl delete resourceclaimtemplate all-mrdma --ignore-not-found
kubectl delete role dynamo-workload-identity-discovery-role --ignore-not-found
kubectl delete rolebinding dynamo-workload-identity-discovery-binding --ignore-not-found
kubectl delete job llama3-405b-stage-weights --ignore-not-found
# [START_EXCLUDE silent]
fi
# [END_EXCLUDE]
# [END hypercomputer_gpu_infer_llama3_405b_deploy_cleanup]

if gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  if gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT_ID:?}"; then
# [START hypercomputer_gpu_infer_llama3_405b_dynamo_cleanup]
for _rel in dynamo-platform kai-scheduler; do
  if helm status "${_rel}" >/dev/null 2>&1; then
    helm uninstall "${_rel}"
  fi
done
# [END hypercomputer_gpu_infer_llama3_405b_dynamo_cleanup]

# [START hypercomputer_gpu_infer_llama3_405b_secret_cleanup]
kubectl delete secret hf-secret --ignore-not-found
# [END hypercomputer_gpu_infer_llama3_405b_secret_cleanup]
  else
    echo "Warning: failed to fetch kubectl credentials for ${CLUSTER_NAME}; skipping Helm and secret cleanup." >&2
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
trap 'kill "${fw_watcher_pid}" 2>/dev/null || true' EXIT

destroy_ok="false"
if [[ -d "cluster-toolkit/${CLUSTER_NAME}" && -x "cluster-toolkit/gcluster" ]]; then
  if (
# [START hypercomputer_gpu_infer_llama3_405b_cluster_cleanup]
(
  cd cluster-toolkit && \
  ./gcluster destroy "${CLUSTER_NAME:?}" --download-dependencies --robust --auto-approve
)
# [END hypercomputer_gpu_infer_llama3_405b_cluster_cleanup]
  ); then
    destroy_ok="true"
  else
    echo "gcluster destroy failed. Removing the GKE cluster with gcloud and retrying..." >&2
    if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      if ! gcloud container clusters delete "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --quiet; then
        echo "Warning: fallback cluster delete returned non-zero; retrying gcluster destroy..." >&2
      fi
    fi
    if (cd cluster-toolkit && ./gcluster destroy "${CLUSTER_NAME:?}" --download-dependencies --robust --auto-approve); then
      destroy_ok="true"
    fi
  fi
else
  echo "Deployment directory cluster-toolkit/${CLUSTER_NAME} not found. Checking for live GKE cluster..." >&2
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    if gcloud container clusters delete "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --quiet; then
      destroy_ok="true"
    fi
  else
    destroy_ok="true"
  fi
fi

# Clean up any leftover GKE ANP (DRANET) subnets and networks
if [[ -n "${CLUSTER_ID}" ]]; then
  gcloud compute networks subnets list --project="${PROJECT_ID}" --regions="${REGION}" --filter="network ~ gke-anp-${CLUSTER_ID:0:8}" --format="value(name)" 2>/dev/null \
    | xargs -r gcloud compute networks subnets delete --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  gcloud compute networks list --project="${PROJECT_ID}" --filter="name ~ gke-anp-${CLUSTER_ID:0:8}" --format="value(name)" 2>/dev/null \
    | xargs -r gcloud compute networks delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

kill "${fw_watcher_pid}" 2>/dev/null || true

if [[ "${destroy_ok}" != "true" ]] || \
   gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
   gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Error: infrastructure teardown did not complete cleanly; preserving gs://${GCS_BUCKET:?}." >&2
  exit 1
fi

echo "[$(date)] ==================== Deleting storage and local artifacts... ===================="
cleanup_err=0
if gcloud storage buckets describe "gs://${GCS_BUCKET:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
# [START hypercomputer_gpu_infer_llama3_405b_cleanup_bucket]
gcloud storage rm --recursive "gs://${GCS_BUCKET:?}"
# [END hypercomputer_gpu_infer_llama3_405b_cleanup_bucket]
  [ "$?" -eq 0 ] || cleanup_err=1
fi

if [[ "${cleanup_err}" -ne 0 ]]; then
  exit "${cleanup_err}"
fi

rm -rf cluster-toolkit dynamo-platform "dynamo-platform-${DYNAMO_RELEASE_VERSION:-1.5.0}.tgz" benchmark.log
echo "[$(date)] ==================== Cleanup completed! ===================="
