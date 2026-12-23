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

# [START hypercomputer_gpu_train_qwen_megatron_slurm_env]
export PROJECT_ID="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-central1
export ZONE="YOUR_ZONE" # for example, us-central1-b
export LUSTRE_ZONE="YOUR_LUSTRE_ZONE" # for example, us-central1-b (same as ZONE, or a zone in another region with Managed Lustre quota)
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 10 chars; start with a-z; only a-z and 0-9
export BUCKET_NAME="YOUR_BUCKET_NAME" # globally unique versioned Cloud Storage bucket for Terraform state
export ARCHIVE_BUCKET="YOUR_ARCHIVE_BUCKET" # globally unique unversioned Cloud Storage bucket for checkpoint archival
export RESERVATION_NAME="YOUR_RESERVATION_NAME" # reservation name, RESERVATION_NAME/reservationBlocks/BLOCK_NAME[/reservationSubBlocks/SUBBLOCK_NAME], or projects/HOST_PROJECT_ID/reservations/...; omit if using Flex-start or Spot VMs
export CLUSTER_TOOLKIT_VERSION="v1.110.0"
export NODE_COUNT=2
export LUSTRE_SIZE_GIB=36000

gcloud config set project "${PROJECT_ID:?}"
gcloud config set billing/quota_project "${PROJECT_ID:?}"
# [END hypercomputer_gpu_train_qwen_megatron_slurm_env]

# Normalize automated runner cluster names (pkb-<run_uri>-cluster) to match the
# Slurm deployment constraint (^[a-z][a-z0-9]{0,9}$).
case "${CLUSTER_NAME}" in
  pkb-*-cluster)
    _cluster_core="${CLUSTER_NAME#pkb-}"
    _cluster_core="$(printf '%s' "${_cluster_core%-cluster}" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')"
    if [ "${#_cluster_core}" -gt 9 ]; then
      _cluster_core="$(printf '%s' "${_cluster_core}" | sha256sum | cut -c1-9)"
    fi
    export CLUSTER_NAME="c${_cluster_core}"
    unset _cluster_core
    ;;
esac

# Derive a dedicated unversioned archive bucket for automated runs when only the
# primary bucket placeholder (YOUR_BUCKET_NAME -> pkb-<run_uri>-bucket) is injected.
case "${BUCKET_NAME}" in
  pkb-*-bucket)
    if [ "${ARCHIVE_BUCKET}" = "YOUR_ARCHIVE_BUCKET" ]; then
      export ARCHIVE_BUCKET="${BUCKET_NAME}-archive"
    fi
    ;;
esac

# Default Managed Lustre to ZONE when LUSTRE_ZONE is unset or left as its
# placeholder. Use a glob pattern so automated sed substitution of the exact
# placeholder string cannot rewrite the comparison itself.
case "${LUSTRE_ZONE:-}" in
  ""|YOUR_LUSTRE_*)
    export LUSTRE_ZONE="${ZONE}"
    ;;
esac
