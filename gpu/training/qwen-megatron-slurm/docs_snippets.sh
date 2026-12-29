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

# [START hypercomputer_gpu_train_qwen_megatron_slurm_auth_login]
gcloud auth login
# [END hypercomputer_gpu_train_qwen_megatron_slurm_auth_login]

# [START hypercomputer_gpu_train_qwen_megatron_slurm_auth_adc]
gcloud auth application-default login
# [END hypercomputer_gpu_train_qwen_megatron_slurm_auth_adc]

# Optional: Read-only check for Compute Engine default service account IAM roles
# [START hypercomputer_gpu_train_qwen_megatron_slurm_check_compute_sa_iam]
(
  set -euo pipefail
  # Check IAM bindings for the Compute Engine default service account
  PROJECT_ID="${PROJECT_ID:?}"
  if ! PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)' 2>/dev/null)" || [[ -z "${PROJECT_NUMBER}" ]]; then
    echo "INFO: Cannot describe project ${PROJECT_ID}; ask a project administrator to verify Compute Engine default service account roles."
    exit 0
  fi
  if ! POLICY="$(gcloud projects get-iam-policy "${PROJECT_ID}" \
      --flatten="bindings[].members" \
      --filter="bindings.members:serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" \
      --format="value(bindings.role)" 2>/dev/null)"; then
    echo "INFO: Cannot read project IAM policy (requires resourcemanager.projects.getIamPolicy). Ask a project administrator to verify the Editor role or the 5 roles listed in Before you begin before deploying."
    exit 0
  fi
  if grep -Eq "^roles/(editor|owner)$" <<< "${POLICY}"; then
    echo "OK: Compute Engine default service account has project Editor/Owner."
    exit 0
  fi
  # Verify all 5 required roles when project Editor/Owner is not bound
  MISSING=()
  for role in roles/compute.instanceAdmin.v1 roles/iam.serviceAccountUser roles/logging.logWriter roles/monitoring.metricWriter roles/storage.objectViewer; do
    grep -Fxq "${role}" <<< "${POLICY}" || MISSING+=("${role}")
  done
  if [[ -z "${MISSING[*]:-}" ]]; then
    echo "OK: Compute Engine default service account has all 5 required roles."
  else
    echo "WARNING: Compute Engine default service account (${PROJECT_NUMBER}-compute@developer.gserviceaccount.com) is missing: ${MISSING[*]}" >&2
    echo "If not covered by a custom role, ask a project administrator to run:" >&2
    for role in "${MISSING[@]}"; do
      echo "  gcloud projects add-iam-policy-binding \"${PROJECT_ID}\" --member=\"serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com\" --role=\"${role}\" --condition=None" >&2
    done
  fi
)
# [END hypercomputer_gpu_train_qwen_megatron_slurm_check_compute_sa_iam]

# Optional: Verify specific A4 reservation readiness and available count
# [START hypercomputer_gpu_train_qwen_megatron_slurm_check_reservation]
RES_NAME="${RESERVATION_NAME:?}"
gcloud compute reservations describe "${RES_NAME%%/*}" \
  --project="${PROJECT_ID:?}" \
  --zone="${ZONE:?}" \
  --format="table(name,status,specificReservationRequired,specificReservation.instanceProperties.machineType.basename(),specificReservation.count,specificReservation.inUseCount)"
# [END hypercomputer_gpu_train_qwen_megatron_slurm_check_reservation]

# Optional: Verify GPUDirect RDMA (gIB) bandwidth across both A4 nodes with NCCL all_gather_perf
# [START hypercomputer_gpu_train_qwen_megatron_slurm_nccl_test]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command="srun --partition=a4high --nodes=${NODE_COUNT:?} --ntasks-per-node=8 --gpus-per-node=8 --mpi=pmix --container-image='docker://us-docker.pkg.dev#gce-ai-infra/gpudirect-gib/nccl-plugin-gib-diagnostic:v1.1.4' bash -c 'source /usr/local/gib/scripts/set_nccl_env.sh && export LD_LIBRARY_PATH=/usr/local/gib/lib64:\${LD_LIBRARY_PATH:-} NCCL_NET=gIB NCCL_SOCKET_IFNAME=enp0s19,enp192s20 OMPI_MCA_btl_tcp_if_include=enp0s19 PMIX_MCA_gds=^ds12 NCCL_DEBUG=WARN && /third_party/nccl-tests/build/all_gather_perf -b 8M -e 8G -f 2 -g 1'"
# [END hypercomputer_gpu_train_qwen_megatron_slurm_nccl_test]

# Download the Slurm workload scripts into ./qwen3-30b-a3b/
# [START hypercomputer_gpu_train_qwen_megatron_slurm_download_scripts]
mkdir -p ./qwen3-30b-a3b
(
  cd ./qwen3-30b-a3b
  curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/training/qwen-megatron-slurm/prepare_dataset.sbatch
  curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/training/qwen-megatron-slurm/pretrain_qwen3_30b_a3b.sbatch
  curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/training/qwen-megatron-slurm/summarize_benchmark.py
)
# [END hypercomputer_gpu_train_qwen_megatron_slurm_download_scripts]

# Optional: Stream live initial pre-training logs from a separate terminal while the job is RUNNING
# [START hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_logs_live]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='tail -F ~/qwen3-30b-a3b/qwen3-30b-a3b-pretrain-$(cat ~/qwen3-30b-a3b/.jobid_pretrain).out'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_logs_live]

# Optional: Stream live checkpoint resumption logs from a separate terminal while the job is RUNNING
# [START hypercomputer_gpu_train_qwen_megatron_slurm_resume_logs_live]
gcloud compute ssh "${LOGIN_NODE:?}" \
  --zone="${ZONE:?}" \
  --project="${PROJECT_ID:?}" \
  --tunnel-through-iap \
  --command='tail -F ~/qwen3-30b-a3b/qwen3-30b-a3b-pretrain-$(cat ~/qwen3-30b-a3b/.jobid_resume).out'
# [END hypercomputer_gpu_train_qwen_megatron_slurm_resume_logs_live]

# Optional: Download TensorBoard event files from Managed Lustre via the login node
# [START hypercomputer_gpu_train_qwen_megatron_slurm_download_tensorboard]
mkdir -p /tmp/tb-logs && \
  gcloud compute scp --recurse \
    --zone="${ZONE:?}" \
    --project="${PROJECT_ID:?}" \
    --tunnel-through-iap \
    "${LOGIN_NODE:?}:~/qwen3-30b-a3b/tb-logs" /tmp/tb-logs && \
  ls -lh /tmp/tb-logs/tb-logs
# [END hypercomputer_gpu_train_qwen_megatron_slurm_download_tensorboard]

# Optional: Install and start TensorBoard locally in an isolated virtual environment
# [START hypercomputer_gpu_train_qwen_megatron_slurm_launch_tensorboard]
python3 -m venv /tmp/tb-venv && \
  /tmp/tb-venv/bin/pip install tensorboard && \
  /tmp/tb-venv/bin/tensorboard --logdir /tmp/tb-logs --port 8080
# [END hypercomputer_gpu_train_qwen_megatron_slurm_launch_tensorboard]
