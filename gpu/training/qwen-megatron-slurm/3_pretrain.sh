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

echo "Submitting Qwen3-30B-A3B Megatron-Bridge pre-training job (50 iterations)..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_submit]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
cd ~/qwen3-30b-a3b
JOB_ID="$(sbatch --parsable --nodes='"${NODE_COUNT:?}"' pretrain_qwen3_30b_a3b.sbatch | cut -d";" -f1)"
echo "${JOB_ID}" > .jobid_pretrain && echo "Submitted pre-training job ${JOB_ID}"'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_submit]

echo "Waiting for pre-training job to complete..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_monitor]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
cd ~/qwen3-30b-a3b
# Poll Slurm queue and stream training and async checkpoint progress
JOB_ID="$(tr -d "[:space:]" < .jobid_pretrain)"
LOG_FILE="qwen3-30b-a3b-pretrain-${JOB_ID:?}.out"
SEEN=0
DEADLINE=$((SECONDS + 3600))
while true; do
  SQ_RC=0
  SQ_OUT="$(squeue -j "${JOB_ID}" -h -o "%T|%M|%R" 2>&1)" || SQ_RC=$?
  if (( SQ_RC != 0 )); then
    if grep -qi "Invalid job id" <<< "${SQ_OUT}"; then break; fi
    echo "WARN: squeue query failed transiently (${SQ_OUT}); retrying..." >&2
  else
    SQ_LINE="$(head -n 1 <<< "${SQ_OUT}")"
    [[ -n "${SQ_LINE}" ]] || break
    IFS="|" read -r SQ_STATE SQ_TIME SQ_REASON <<< "${SQ_LINE}"
    case "${SQ_STATE}" in
      PENDING|CONFIGURING|RUNNING|COMPLETING|SUSPENDED|REQUEUED|STAGE_OUT|SIGNALING) ;;
      *) break ;;
    esac
    echo "Job ${JOB_ID}: ${SQ_STATE} elapsed=${SQ_TIME} ${SQ_REASON}"
    if [[ "${SQ_STATE}" == "PENDING" ]] && grep -Eqi "held|fail|NeverSatisfied|BadConstraints|InvalidAccount|InvalidQOS|PartitionDown|PartitionInactive|QOSMax|AssocMax|user env" <<< "${SQ_REASON}"; then
      echo "ERROR: Pre-training job ${JOB_ID} is blocked in Slurm queue (${SQ_STATE} ${SQ_REASON})." >&2
      scontrol show job "${JOB_ID}" >&2 || true
      exit 1
    fi
  fi
  if [[ -f "${LOG_FILE}" ]]; then
    TOTAL="$(wc -l < "${LOG_FILE}")"
    if (( TOTAL > SEEN )); then
      sed -n "$((SEEN + 1)),${TOTAL}p" "${LOG_FILE}" | grep -E "World size:|Sourcing /|Container versions:|time to initialize megatron|successfully loaded|load-checkpoint|iteration +[0-9]+/|scheduled an async|save-checkpoint|successfully saved" || true
      SEEN="${TOTAL}"
    fi
  fi
  if (( SECONDS >= DEADLINE )); then
    echo "ERROR: Timed out waiting for pre-training job ${JOB_ID} (still in Slurm queue)." >&2
    exit 1
  fi
  sleep 30
done
# Wait for final job state in Slurm accounting (sacct)
for _ in 1 2 3 4 5 6; do
  STATE="$(sacct -X -n -P -j "${JOB_ID}" -o State | head -n 1 | cut -d"|" -f1 | awk "{print \$1}")"
  if [[ -n "${STATE}" && "${STATE}" != PENDING && "${STATE}" != RUNNING && "${STATE}" != COMPLETING ]]; then break; fi
  sleep 5
done
sacct -X -j "${JOB_ID}" --format=JobID,JobName%25,Partition,NNodes,Elapsed,State,ExitCode
# Verify job completed cleanly and inspect outputs
[[ -f "${LOG_FILE}" ]] || { echo "ERROR: Expected log file ${LOG_FILE} not found (state=${STATE:-UNKNOWN})." >&2; exit 1; }
[[ "${STATE}" == "COMPLETED" ]] || { echo "ERROR: Pre-training job ${JOB_ID} ended with state=${STATE}." >&2; tail -n 50 "${LOG_FILE}" >&2; exit 1; }
grep -E "(World size:|Sourcing /|iteration +(1|4|5|6|24|25|26|27|28|49|50)/|scheduled an async|successfully saved|save-checkpoint)" "${LOG_FILE}"
python3 summarize_benchmark.py "${LOG_FILE}"
grep -Eq "successfully saved checkpoint from iteration +50\b" "${LOG_FILE}"
[[ "$(tr -d "[:space:]" < checkpoints/latest_checkpointed_iteration.txt)" == "50" ]]'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_monitor]

echo "Inspecting Managed Lustre checkpoints..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_verify_checkpoints]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='cd ~/qwen3-30b-a3b && cat checkpoints/latest_checkpointed_iteration.txt && echo && du -sh checkpoints/iter_* && ls -lh checkpoints/iter_0000050 | head -n 25'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_verify_checkpoints]

echo "Capturing Run 1 pre-training log to pretrain_run1.log..."
PRETRAIN_JOB_ID="$(gcloud compute ssh "${LOGIN_NODE}" \
  --zone="${ZONE}" \
  --project="${PROJECT_ID}" \
  --tunnel-through-iap \
  --command='tr -d "[:space:]" < ~/qwen3-30b-a3b/.jobid_pretrain')"
gcloud compute scp \
  --zone="${ZONE}" \
  --project="${PROJECT_ID}" \
  --tunnel-through-iap \
  "${LOGIN_NODE}:~/qwen3-30b-a3b/qwen3-30b-a3b-pretrain-${PRETRAIN_JOB_ID:?}.out" \
  ./pretrain_run1.log

echo "Initial 50-iteration pre-training completed."
