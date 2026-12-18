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

DESTROY_RC=0
if [[ -d "cluster-toolkit" && -x "cluster-toolkit/gcluster" && -d "cluster-toolkit/${CLUSTER_NAME:?}" ]]; then
  echo "Destroying Cluster Toolkit deployment ${CLUSTER_NAME} (approximately 16 to 20 minutes)..."
  pushd cluster-toolkit >/dev/null
# [START hypercomputer_gpu_train_qwen_megatron_slurm_cluster_cleanup]
(
  set -euo pipefail
  # Abort if unrelated VPC networks match CLUSTER_NAME before running --robust
  ALL_NETS="$(gcloud compute networks list \
    --project="${PROJECT_ID:?}" \
    --filter="name~${CLUSTER_NAME:?}" \
    --format="value(name)")" || exit 1
  OTHER_NETS="$(printf '%s\n' "${ALL_NETS}" | awk -v p="${CLUSTER_NAME:?}" 'NF && $0 != p "-net-0" && $0 != p "-rdma-net"')" || exit 1
  if [[ -n "${OTHER_NETS}" ]]; then
    echo "ERROR: Other VPC networks match substring '${CLUSTER_NAME}':" >&2
    echo "${OTHER_NETS}" >&2
    echo "Run ./gcluster destroy \"${CLUSTER_NAME}\" --auto-approve (without --robust) instead." >&2
    exit 1
  fi
  # Destroy cluster resources including compute nodes, Managed Lustre, and VPCs
  ./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve
)
# [END hypercomputer_gpu_train_qwen_megatron_slurm_cluster_cleanup]
  DESTROY_RC=$?
  popd >/dev/null
else
  echo "No local deployment directory found at cluster-toolkit/${CLUSTER_NAME}; skipping gcluster destroy."
fi

echo "Verifying no cluster VPC networks, Compute Engine VMs, or Managed Lustre instances remain..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_verify_cleanup]
(
  set -euo pipefail
  # Check for remaining VPC networks, Compute Engine VMs, or Managed Lustre instances
  LEAKED_NETS="$(gcloud compute networks list --project="${PROJECT_ID:?}" \
    --filter="name~^${CLUSTER_NAME:?}-" --format="value(name)")"
  LEAKED_VMS="$(gcloud compute instances list --project="${PROJECT_ID:?}" \
    --zones="${ZONE:?}" \
    --filter="labels.ghpc_deployment=${CLUSTER_NAME:?} OR labels.slurm_cluster_name=${CLUSTER_NAME:?}" \
    --format="value(name)")"
  LEAKED_LUSTRE="$(gcloud lustre instances list --project="${PROJECT_ID:?}" \
    --location=- \
    --filter="name~/instances/${CLUSTER_NAME:?}-lustre$" --format="value(name)")"
  if [[ -n "${LEAKED_NETS}" || -n "${LEAKED_VMS}" || -n "${LEAKED_LUSTRE}" ]]; then
    echo "ERROR: Leaked cluster resources remain:" >&2
    [[ -n "${LEAKED_NETS}" ]] && echo "  VPC networks: ${LEAKED_NETS}" >&2
    [[ -n "${LEAKED_VMS}" ]] && echo "  Compute VMs: ${LEAKED_VMS}" >&2
    [[ -n "${LEAKED_LUSTRE}" ]] && echo "  Managed Lustre: ${LEAKED_LUSTRE}" >&2
    exit 1
  fi
  echo "Verified: 0 leaked VPC networks, Compute Engine VMs, or Managed Lustre instances."
)
# [END hypercomputer_gpu_train_qwen_megatron_slurm_verify_cleanup]
LEAK_CHECK_RC=$?

if [[ "${DESTROY_RC}" -ne 0 || "${LEAK_CHECK_RC}" -ne 0 ]]; then
  echo "ERROR: Preserving Terraform state bucket gs://${BUCKET_NAME} because destroy or leak verification failed (destroy_rc=${DESTROY_RC}, leak_check_rc=${LEAK_CHECK_RC})." >&2
  exit 1
fi

BUCKET_RC=0
if gcloud storage buckets describe "gs://${BUCKET_NAME:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  echo "Deleting Terraform state bucket gs://${BUCKET_NAME}..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_tf_bucket_delete]
gcloud storage rm --recursive "gs://${BUCKET_NAME:?}"
# [END hypercomputer_gpu_train_qwen_megatron_slurm_tf_bucket_delete]
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    BUCKET_RC="${rc}"
  fi
else
  echo "Terraform state bucket gs://${BUCKET_NAME} does not exist; skipping."
fi

if gcloud storage buckets describe "gs://${ARCHIVE_BUCKET:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  echo "Deleting checkpoint archive bucket gs://${ARCHIVE_BUCKET}..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_archive_bucket_delete]
gcloud storage rm --recursive "gs://${ARCHIVE_BUCKET:?}"
# [END hypercomputer_gpu_train_qwen_megatron_slurm_archive_bucket_delete]
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    BUCKET_RC="${rc}"
  fi
else
  echo "Checkpoint archive bucket gs://${ARCHIVE_BUCKET} does not exist; skipping."
fi

if [[ "${BUCKET_RC}" -ne 0 ]]; then
  echo "ERROR: Failed to delete one or more Cloud Storage buckets." >&2
  exit "${BUCKET_RC}"
fi

rm -rf cluster-toolkit qwen3-30b-a3b data_prep.log pretrain_run1.log pretrain_resume.log
echo "Cleanup complete."
