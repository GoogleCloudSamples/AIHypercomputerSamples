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

set -euo pipefail

: "${CLUSTER_TOOLKIT_VERSION:?CLUSTER_TOOLKIT_VERSION must be set (see 0_env.sh)}"

echo "Running preflight checks..."
(
  set -e
  for _cmd in gcloud kubectl envsubst openssl curl tar; do
    command -v "${_cmd}" >/dev/null 2>&1 || { echo "Error: required command not found: ${_cmd}" >&2; exit 1; }
  done
  : "${PROJECT_ID:?}" "${REGION:?}" "${ZONE:?}" "${CLUSTER_NAME:?}" "${MODEL_BUCKET:?}" "${TERRAFORM_BUCKET:?}" "${HF_TOKEN:?}"
  for _pair in "PROJECT_ID=${PROJECT_ID}" "REGION=${REGION}" "ZONE=${ZONE}" "CLUSTER_NAME=${CLUSTER_NAME}" "MODEL_BUCKET=${MODEL_BUCKET}" "HF_TOKEN=${HF_TOKEN}"; do
    case "${_pair#*=}" in YOUR_*|*[[:space:]]*) echo "Error: ${_pair%%=*} contains a placeholder or whitespace." >&2; exit 1 ;; esac
  done
  [[ "${CLUSTER_NAME}" =~ ^[a-z]([a-z0-9-]{0,18}[a-z0-9])?$ ]] || { echo "Error: CLUSTER_NAME must be 1-20 lowercase letters, numbers, or hyphens, starting with a letter." >&2; exit 1; }
  [[ "${ZONE}" == "${REGION}-"* ]] || { echo "Error: ZONE (${ZONE}) must be in REGION (${REGION})." >&2; exit 1; }
  [ "$(printf '%s' "${TERRAFORM_BUCKET}" | wc -c)" -le 63 ] || { echo "Error: TERRAFORM_BUCKET (${TERRAFORM_BUCKET}) exceeds 63 characters." >&2; exit 1; }
)
# [START hypercomputer_gpu_infer_deepseek_r1_preflight]
curl -fsSL --retry 3 -H "Authorization: Bearer ${HF_TOKEN:?}" "https://huggingface.co/api/whoami-v2" >/dev/null
if [ "${USE_FLEX_START:-false}" != "true" ] && [ "${USE_SPOT:-false}" != "true" ] && \
   [ -n "${RESERVATION_NAME:-}" ] && [[ "${RESERVATION_NAME}" != YOUR_* && "${RESERVATION_NAME}" != "none" && "${RESERVATION_NAME}" != */* ]]; then
  gcloud compute reservations describe "${RESERVATION_NAME}" --zone="${ZONE:?}" --project="${PROJECT_ID:?}" >/dev/null
fi
# [END hypercomputer_gpu_infer_deepseek_r1_preflight]

echo "Downloading Cluster Toolkit ${CLUSTER_TOOLKIT_VERSION}..."
# [START hypercomputer_gpu_infer_deepseek_r1_toolkit_download]
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)              BUNDLE="gcluster_bundle_linux_amd64.tgz" ;;
  Linux-aarch64|Linux-arm64) BUNDLE="gcluster_bundle_linux_arm64.tgz" ;;
  Darwin-x86_64)             BUNDLE="gcluster_bundle_mac_amd64.tgz" ;;
  Darwin-arm64)              BUNDLE="gcluster_bundle_mac_arm64.tgz" ;;
  *) BUNDLE=""; echo "Unsupported platform: $(uname -s)-$(uname -m)" >&2 ;;
esac
mkdir -p cluster-toolkit
curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${CLUSTER_TOOLKIT_VERSION}/${BUNDLE:?}" \
  | tar -xz -C cluster-toolkit
./cluster-toolkit/gcluster --version
# [END hypercomputer_gpu_infer_deepseek_r1_toolkit_download]

echo "Creating the Cloud Storage bucket for the Terraform state..."
# [START hypercomputer_gpu_infer_deepseek_r1_tf_bucket_create]
if ! gcloud storage buckets describe "gs://${TERRAFORM_BUCKET:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://${TERRAFORM_BUCKET}" \
      --default-storage-class=STANDARD \
      --project="${PROJECT_ID}" \
      --location="${REGION:?}" \
      --uniform-bucket-level-access
fi
# [END hypercomputer_gpu_infer_deepseek_r1_tf_bucket_create]

echo "Configuring the Cluster Toolkit deployment file..."
# [START hypercomputer_gpu_infer_deepseek_r1_deployment_configure]
cat <<EOF > cluster-toolkit/examples/gke-a4/gke-a4-deployment.yaml
terraform_backend_defaults:
  type: gcs
  configuration:
    bucket: ${TERRAFORM_BUCKET}

vars:
  project_id: ${PROJECT_ID}
  deployment_name: ${CLUSTER_NAME}
  region: ${REGION}
  zone: ${ZONE}
  authorized_cidr: ${AUTHORIZED_CIDR:-0.0.0.0/0}

## Choose ONE consumption model from the options below (default is Specific Reservation):

## --- Option 1: Specific Reservation ---
  reservation_affinity:
    consume_reservation_type: SPECIFIC_RESERVATION
    specific_reservations:
    - name: ${RESERVATION_NAME}
  static_node_count: 2

## --- Option 2: DWS Flex Start ---
  #enable_flex_start: true
  #static_node_count: null

## --- Option 3: DWS Flex Start + Queued Provisioning ---
  #enable_flex_start: true
  #enable_queued_provisioning: true
  #static_node_count: null

## --- Option 4: Spot ---
  #spot: true
  #static_node_count: 2
  #placement_policy:
  #  type: COMPACT
EOF
# [END hypercomputer_gpu_infer_deepseek_r1_deployment_configure]

echo "Deploying the cluster (this takes ~20-45 minutes)..."
# [START hypercomputer_gpu_infer_deepseek_r1_cluster_create]
(cd cluster-toolkit && ./gcluster deploy -d examples/gke-a4/gke-a4-deployment.yaml examples/gke-a4/gke-a4.yaml \
    --download-dependencies \
    --auto-approve -w)
# [END hypercomputer_gpu_infer_deepseek_r1_cluster_create]

# [START hypercomputer_gpu_infer_deepseek_r1_cluster_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
    --project="${PROJECT_ID:?}" \
    --location="${REGION:?}"

# [START_EXCLUDE silent]
echo "Waiting for the JobSet controller and the gIB NCCL installer to be ready..."
LIMIT=60
count=0
until kubectl get deployment/jobset-controller -n jobset-system >/dev/null 2>&1 && \
      kubectl get daemonset/nccl-rdma-installer -n kube-system >/dev/null 2>&1; do
  if [ "${count}" -ge "${LIMIT}" ]; then
    echo "Error: timeout waiting for the JobSet controller and gIB installer to be created." >&2
    exit 1
  fi
  sleep 5
  count=$((count + 1))
done
# [END_EXCLUDE]
kubectl rollout status deployment/jobset-controller -n jobset-system --timeout=300s
kubectl rollout status daemonset/nccl-rdma-installer -n kube-system --timeout=900s
# [END hypercomputer_gpu_infer_deepseek_r1_cluster_get_creds]

echo "Success! Cluster ${CLUSTER_NAME} is ready for deployment."
