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

echo "Submitting Qwen3-30B-A3B checkpoint resume job (iterations 50 -> 55)..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_resume_submit]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
cd ~/qwen3-30b-a3b
[[ "$(tr -d "[:space:]" < checkpoints/latest_checkpointed_iteration.txt)" == "50" ]] || { echo "ERROR: Expected iteration 50 checkpoint before resume." >&2; exit 1; }
RESUME_JOB="$(TRAIN_ITERS=55 sbatch --parsable --nodes='"${NODE_COUNT:?}"' pretrain_qwen3_30b_a3b.sbatch | cut -d";" -f1)"
echo "${RESUME_JOB}" > .jobid_resume && echo "Submitted resume job ${RESUME_JOB}"'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_resume_submit]

echo "Waiting for checkpoint resume job to complete..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_resume_monitor]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
cd ~/qwen3-30b-a3b
# Poll Slurm queue and stream checkpoint resume progress
RESUME_JOB="$(tr -d "[:space:]" < .jobid_resume)"
LOG_FILE="qwen3-30b-a3b-pretrain-${RESUME_JOB:?}.out"
SEEN=0
DEADLINE=$((SECONDS + 3600))
while true; do
  SQ_RC=0
  SQ_OUT="$(squeue -j "${RESUME_JOB}" -h -o "%T|%M|%R" 2>&1)" || SQ_RC=$?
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
    echo "Job ${RESUME_JOB}: ${SQ_STATE} elapsed=${SQ_TIME} ${SQ_REASON}"
    if [[ "${SQ_STATE}" == "PENDING" ]] && grep -Eqi "held|fail|NeverSatisfied|BadConstraints|InvalidAccount|InvalidQOS|PartitionDown|PartitionInactive|QOSMax|AssocMax|user env" <<< "${SQ_REASON}"; then
      echo "ERROR: Resume job ${RESUME_JOB} is blocked in Slurm queue (${SQ_STATE} ${SQ_REASON})." >&2
      scontrol show job "${RESUME_JOB}" >&2 || true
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
    echo "ERROR: Timed out waiting for resume job ${RESUME_JOB} (still in Slurm queue)." >&2
    exit 1
  fi
  sleep 30
done
# Wait for final job state in Slurm accounting (sacct)
for _ in 1 2 3 4 5 6; do
  STATE="$(sacct -X -n -P -j "${RESUME_JOB}" -o State | head -n 1 | cut -d"|" -f1 | awk "{print \$1}")"
  if [[ -n "${STATE}" && "${STATE}" != PENDING && "${STATE}" != RUNNING && "${STATE}" != COMPLETING ]]; then break; fi
  sleep 5
done
sacct -X -j "${RESUME_JOB}" --format=JobID,JobName%25,Partition,NNodes,Elapsed,State,ExitCode
# Verify job completed cleanly and inspect outputs
[[ -f "${LOG_FILE}" ]] || { echo "ERROR: Expected log file ${LOG_FILE} not found (state=${STATE:-UNKNOWN})." >&2; exit 1; }
[[ "${STATE}" == "COMPLETED" ]] || { echo "ERROR: Resume job ${RESUME_JOB} ended with state=${STATE}." >&2; tail -n 50 "${LOG_FILE}" >&2; exit 1; }
grep -E "(successfully loaded|load-checkpoint|iteration +(51|52|53|54|55)/|successfully saved)" "${LOG_FILE}"
python3 summarize_benchmark.py "${LOG_FILE}"
grep -Eq "successfully loaded checkpoint.*at iteration 50\b" "${LOG_FILE}"
grep -Eq "successfully saved checkpoint from iteration +55\b" "${LOG_FILE}"
[[ "$(tr -d "[:space:]" < checkpoints/latest_checkpointed_iteration.txt)" == "55" ]]'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_resume_monitor]

echo "Capturing resume log to pretrain_resume.log..."
RESUME_JOB_ID="$(gcloud compute ssh "${LOGIN_NODE}" \
  --zone="${ZONE}" \
  --project="${PROJECT_ID}" \
  --tunnel-through-iap \
  --command='tr -d "[:space:]" < ~/qwen3-30b-a3b/.jobid_resume')"
gcloud compute scp \
  --zone="${ZONE}" \
  --project="${PROJECT_ID}" \
  --tunnel-through-iap \
  "${LOGIN_NODE}:~/qwen3-30b-a3b/qwen3-30b-a3b-pretrain-${RESUME_JOB_ID:?}.out" \
  ./pretrain_resume.log

echo "Checkpoint resumption through iteration 55 completed."
