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

LOGIN_NODE="${LOGIN_NODE:-$(gcloud compute instances list \
  --project="${PROJECT_ID:?}" \
  --zones="${ZONE:?}" \
  --filter="labels.ghpc_deployment=${CLUSTER_NAME:?} AND name~login" \
  --format="value(name)" | head -n 1)}"
: "${LOGIN_NODE:?Could not find Slurm login node for cluster ${CLUSTER_NAME}}"

echo "Archiving checkpoint iter_0000055 to gs://${ARCHIVE_BUCKET:?}/qwen3-30b-a3b/checkpoints/..."
set +o pipefail
# [START hypercomputer_gpu_train_qwen_megatron_slurm_archive_checkpoint]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
srun --partition=a4high --nodes=1 --ntasks=1 --cpus-per-task=64 bash -s '"${ARCHIVE_BUCKET:?}"' <<'\''SRUN_EOF'\''
set -euo pipefail
# Keep gcloud SQLite and upload tracker state on local /tmp instead of Lustre /home
export CLOUDSDK_CONFIG="/tmp/gcloud-archive-${SLURM_JOB_ID:-$$}"
trap "rm -rf -- \"${CLOUDSDK_CONFIG}\"" EXIT
# Enable parallel composite uploads with least-privilege roles/storage.objectUser
# (which omits storage.buckets.get); ARCHIVE_BUCKET is created as STANDARD with
# no retention policy or default object holds.
export CLOUDSDK_STORAGE_PARALLEL_COMPOSITE_UPLOAD_COMPATIBILITY_CHECK=False
# Upload iter_0000055 shards from an A4 compute node
CKPT_DIR="${HOME}/qwen3-30b-a3b/checkpoints"
DEST="gs://$1/qwen3-30b-a3b/checkpoints"
gcloud storage cp --recursive "${CKPT_DIR}/iter_0000055" "${DEST}/"
# Verify shard count matches Lustre before publishing latest checkpoint pointers
LOCAL_SHARDS="$(find "${CKPT_DIR}/iter_0000055" -maxdepth 1 -type f -name "*.distcp" | wc -l)"
GCS_SHARDS="$( (gcloud storage ls "${DEST}/iter_0000055/*.distcp" 2>/dev/null || true) | wc -l)"
echo "Archive verification: shards=${GCS_SHARDS}/${LOCAL_SHARDS}"
[[ "${LOCAL_SHARDS}" -gt 0 && "${GCS_SHARDS}" -eq "${LOCAL_SHARDS}" ]]
gcloud storage cp "${CKPT_DIR}/latest_checkpointed_iteration.txt" "${CKPT_DIR}/latest_train_state.pt" "${DEST}/"
SRUN_EOF' && \
gcloud storage ls "gs://${ARCHIVE_BUCKET:?}/qwen3-30b-a3b/checkpoints/" && \
gcloud storage ls "gs://${ARCHIVE_BUCKET:?}/qwen3-30b-a3b/checkpoints/iter_0000055/" | head -n 25
# [END hypercomputer_gpu_train_qwen_megatron_slurm_archive_checkpoint]
set -o pipefail

echo "Checkpoint archival completed."
