#!/bin/bash

# Copyright 2026 Google LLC. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Prepare your environment) first.\n' >&2
    return 1
  fi
}

_aihc_require_env "pt-cuj-008-autopilot"

# [START hypercomputer_gpu_train_ray_verl_auto_create_env]
# Use Python 3.11 or 3.12 (avoid Python 3.14) for compatibility with ray[default]==2.47.0.
if [ ! -d "env" ]; then
  echo "Creating local virtual environment for Ray client..."
  python3 -m venv env
else
  echo "Found virtual environment env, not recreating"
fi

source env/bin/activate
pip3 install --upgrade pip
pip3 install "ray[default]==2.47.0"
# [END hypercomputer_gpu_train_ray_verl_auto_create_env]

# 1. Modify runtime-env.yaml based on GPU type if needed
# (e.g. if using H200, use nccl.a3u.conf instead of nccl.a4.conf)
if [[ "${GPU_TYPE:-}" == *"h200"* ]]; then
    echo "H200 GPU detected. Updating NCCL_CONF_FILE in runtime-env.yaml..."
    # [START hypercomputer_gpu_train_ray_verl_auto_seth200]
    sed -i 's|/usr/local/gib/configs/nccl.a4.conf|/usr/local/gib/configs/nccl.a3u.conf|g' runtime-env.yaml
    # [END hypercomputer_gpu_train_ray_verl_auto_seth200]
fi

# 2. Port forwarding setup
# [START hypercomputer_gpu_train_ray_verl_auto_get_svc]
{ [ "${AIHC_ENV_OK:-}" = "1" ] || . "${HOME}/.config/aihypercomputer/pt-cuj-008-autopilot.env"; } && \
  _aihc_require_env "pt-cuj-008-autopilot" && \
  SVC_NAME="$(kubectl get svc -n "${NAMESPACE}" -l "ray.io/cluster=b200-ray-cluster-dranet,ray.io/node-type=head" -o jsonpath='{.items[0].metadata.name}')" && \
  { [ -n "${SVC_NAME}" ] || { printf 'Error: Ray head service not found in namespace %s. Verify the RayCluster is running first.\n' "${NAMESPACE}" >&2; false; }; } && \
  echo "Ray head service name: ${SVC_NAME}"
# [END hypercomputer_gpu_train_ray_verl_auto_get_svc]

if [ -z "${SVC_NAME}" ]; then
    echo "No service found for cluster b200-ray-cluster-dranet and label ray.io/node-type=head" >&2
    kubectl get svc -n "${NAMESPACE}" >&2
    exit 1
fi

# Start port forwarding in background with auto-restart (bound to loopback only)
# [START hypercomputer_gpu_train_ray_verl_auto_ray_port_fwd]
echo "Waiting for Ray head Pod to be Ready before starting port-forwarding..."
kubectl wait --for=condition=ready pod \
  -l "ray.io/cluster=b200-ray-cluster-dranet,ray.io/node-type=head" \
  -n "${NAMESPACE}" --timeout=300s && {
  echo "Starting auto-restarting port-forwarding to ${SVC_NAME} on 127.0.0.1:8265..."
  run_port_forward() {
      local child_pid=""
      trap '[ -n "${child_pid}" ] && kill "${child_pid}" 2>/dev/null || true; exit 0' TERM INT
      while true; do
          kubectl port-forward --address 127.0.0.1 svc/"${SVC_NAME}" 8265:8265 -n "${NAMESPACE}" >/dev/null &
          child_pid=$!
          wait "${child_pid}" || echo "Warning: port-forward exited; retrying in 1s..." >&2
          child_pid=""
          sleep 1
      done
  }
  run_port_forward &
  PF_LOOP_PID=$!
  export RAY_ADDRESS="http://localhost:8265"
}
# [END hypercomputer_gpu_train_ray_verl_auto_ray_port_fwd]

# Ensure we kill port forwarding on exit without overwriting exit status
cleanup() {
    local exit_code=$?
    echo "Cleaning up..."
    if [ -n "${PF_LOOP_PID:-}" ]; then
        kill "${PF_LOOP_PID}" 2>/dev/null || true
    fi
    fuser -k 8265/tcp >/dev/null 2>&1 || true
    exit "${exit_code}"
}
trap cleanup EXIT

# Wait for port to be ready
echo "Waiting for port 8265 to be open..."
TIMEOUT=30
while ! (exec 3<>/dev/tcp/127.0.0.1/8265) 2>/dev/null; do
    sleep 1
    TIMEOUT=$((TIMEOUT - 1))
    if [ $TIMEOUT -eq 0 ]; then
        echo "Error: Port forwarding failed to start in time." >&2
        exit 1
    fi
done
echo "Port 8265 is open. Port-forwarding is ready."

# 3. Submit the job
echo "Submitting Ray job (async)..."
# [START hypercomputer_gpu_train_ray_verl_auto_job_submit]
RUN_ID="${RUN_ID:-run-$(date +%Y%m%d-%H%M%S)}"
echo "Checkpoints for this run will be saved to /data/verl/checkpoints/${RUN_ID}"
SUBMIT_OUT=$(ray job submit \
  --address "http://localhost:8265" \
  --no-wait \
  --runtime-env runtime-env.yaml \
  -- \
  bash -c "
      cd /data/verl && PYTHONUNBUFFERED=1 python3 -m verl.trainer.main_ppo \
      data.train_files=/data/gsm8k/train.parquet \
      data.val_files=/data/gsm8k/test.parquet \
      data.train_batch_size=256 \
      data.max_prompt_length=512 \
      data.max_response_length=512 \
      actor_rollout_ref.model.path=/data/Qwen2.5-32B-Instruct \
      actor_rollout_ref.actor.optim.lr=1e-5 \
      actor_rollout_ref.actor.ppo_mini_batch_size=256 \
      actor_rollout_ref.actor.ppo_micro_batch_size_per_gpu=16 \
      actor_rollout_ref.rollout.name=vllm \
      actor_rollout_ref.rollout.log_prob_micro_batch_size_per_gpu=8 \
      actor_rollout_ref.rollout.tensor_model_parallel_size=8 \
      actor_rollout_ref.rollout.gpu_memory_utilization=0.6 \
      actor_rollout_ref.ref.log_prob_micro_batch_size_per_gpu=4 \
      actor_rollout_ref.actor.strategy=fsdp2 \
      algorithm.kl_ctrl.kl_coef=0.001 \
      trainer.logger=console \
      trainer.val_before_train=False \
      trainer.n_gpus_per_node=8 \
      trainer.nnodes=2 \
      trainer.save_freq=10 \
      trainer.test_freq=10 \
      trainer.total_training_steps=10 \
      trainer.default_local_dir=/data/verl/checkpoints/${RUN_ID} \
      algorithm.adv_estimator=grpo \
      actor_rollout_ref.rollout.n=8 \
      actor_rollout_ref.actor.use_torch_compile=False \
      actor_rollout_ref.actor.fsdp_config.use_torch_compile=False \
      actor_rollout_ref.ref.use_torch_compile=False \
      actor_rollout_ref.ref.fsdp_config.use_torch_compile=False \
      trainer.total_epochs=1")
echo "${SUBMIT_OUT}"
JOB_ID=$(echo "${SUBMIT_OUT}" | grep "submitted successfully" | awk -F"'" '{print $2}' || true)
# [END hypercomputer_gpu_train_ray_verl_auto_job_submit]

if [ -z "${JOB_ID}" ]; then
    echo "Error: Failed to extract Job ID from submission output." >&2
    echo "Output was: ${SUBMIT_OUT}" >&2
    exit 1
fi
echo "Job submitted successfully. Job ID: ${JOB_ID}"

# Follow logs and monitor status
FAIL_COUNT=0
while true; do
    # Fetch job status via Ray JobSubmissionClient for robustness
    STATUS=$(python3 -c "
from ray.job_submission import JobSubmissionClient
try:
    client = JobSubmissionClient('http://localhost:8265')
    print(client.get_job_status('${JOB_ID}').value)
except Exception:
    pass
" 2>/dev/null || true)

    if [ -z "$STATUS" ]; then
        echo "Unable to get job status. Retrying..."
        ((FAIL_COUNT++))
        if [ "$FAIL_COUNT" -ge 12 ]; then
            echo "Error: Repeatedly failed to get job status. Exiting." >&2
            exit 1
        fi
        sleep 5
        continue
    fi
    FAIL_COUNT=0

    if [[ "$STATUS" == "SUCCEEDED" || "$STATUS" == "FAILED" || "$STATUS" == "STOPPED" ]]; then
        echo "Job finished with status: ${STATUS}"
        ray job logs "${JOB_ID}" --address "http://localhost:8265" || true
        if [[ "$STATUS" == "FAILED" || "$STATUS" == "STOPPED" ]]; then
            echo "Job execution failed with status: ${STATUS}" >&2
            exit 1
        fi
        echo "Job execution completed successfully."
        exit 0
    fi

    echo "Streaming logs (will restart if connection is lost)..."
    ray job logs "${JOB_ID}" --address "http://localhost:8265" --follow || true

    sleep 5
done
