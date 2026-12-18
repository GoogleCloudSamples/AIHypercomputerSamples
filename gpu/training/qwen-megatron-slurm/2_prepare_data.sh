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

echo "Staging workload scripts into ./qwen3-30b-a3b and uploading to ${LOGIN_NODE}..."
mkdir -p ./qwen3-30b-a3b
cp -f prepare_dataset.sbatch pretrain_qwen3_30b_a3b.sbatch summarize_benchmark.py ./qwen3-30b-a3b/

# [START hypercomputer_gpu_train_qwen_megatron_slurm_upload_scripts]
gcloud compute scp --recurse ./qwen3-30b-a3b "${LOGIN_NODE:?}":~/ \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap
# [END hypercomputer_gpu_train_qwen_megatron_slurm_upload_scripts]

echo "Submitting dataset preparation Slurm job..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_data_prep_submit]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
cd ~/qwen3-30b-a3b
chmod +x prepare_dataset.sbatch pretrain_qwen3_30b_a3b.sbatch summarize_benchmark.py
JOB_ID="$(sbatch --parsable prepare_dataset.sbatch | cut -d";" -f1)"
echo "${JOB_ID}" > .jobid_prep && echo "Submitted dataset prep job ${JOB_ID}"'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_data_prep_submit]

echo "Waiting for dataset preparation job to complete..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_data_prep_wait]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='set -euo pipefail
cd ~/qwen3-30b-a3b
# Poll Slurm queue and stream dataset prep milestones
JOB_ID="$(tr -d "[:space:]" < .jobid_prep)"
LOG_FILE="qwen3-30b-a3b-data-prep-${JOB_ID:?}.out"
SEEN=0
DEADLINE=$((SECONDS + 1800))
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
      echo "ERROR: Dataset prep job ${JOB_ID} is blocked in Slurm queue (${SQ_STATE} ${SQ_REASON})." >&2
      scontrol show job "${JOB_ID}" >&2 || true
      exit 1
    fi
  fi
  if [[ -f "${LOG_FILE}" ]]; then
    TOTAL="$(wc -l < "${LOG_FILE}")"
    if (( TOTAL > SEEN )); then
      sed -n "$((SEEN + 1)),${TOTAL}p" "${LOG_FILE}" | grep -E "Importing |Downloading |Extracting |Creating squashfs|Saved Qwen3|Tokenizing |Processed [0-9]+ documents|Persisting |stripe_count=|Dataset preparation complete\." || true
      SEEN="${TOTAL}"
    fi
  fi
  if (( SECONDS >= DEADLINE )); then
    echo "ERROR: Timed out waiting for dataset prep job ${JOB_ID} (still in Slurm queue)." >&2
    exit 1
  fi
  sleep 20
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
[[ "${STATE}" == "COMPLETED" ]] || { echo "ERROR: Dataset prep job ${JOB_ID} ended with state=${STATE}." >&2; tail -n 50 "${LOG_FILE}" >&2; exit 1; }
tail -n 25 "${LOG_FILE}"
grep -q "Dataset preparation complete." "${LOG_FILE}"'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_data_prep_wait]

echo "Capturing dataset preparation log to data_prep.log..."
PREP_JOB_ID="$(gcloud compute ssh "${LOGIN_NODE}" \
  --zone="${ZONE}" \
  --project="${PROJECT_ID}" \
  --tunnel-through-iap \
  --command='tr -d "[:space:]" < ~/qwen3-30b-a3b/.jobid_prep')"
gcloud compute scp \
  --zone="${ZONE}" \
  --project="${PROJECT_ID}" \
  --tunnel-through-iap \
  "${LOGIN_NODE}:~/qwen3-30b-a3b/qwen3-30b-a3b-data-prep-${PREP_JOB_ID:?}.out" \
  ./data_prep.log

echo "Dataset preparation job completed."
