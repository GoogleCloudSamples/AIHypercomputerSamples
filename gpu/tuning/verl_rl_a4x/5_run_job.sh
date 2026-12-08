#!/bin/bash
#
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

echo "Fetching Ray head pod name..."
# [START hypercomputer_gpu_train_ray_verl_a4x_get_head_pod]
export HEAD_POD=$(kubectl get pod -n "${NAMESPACE}" -l ray.io/node-type=head -o jsonpath='{.items[0].metadata.name}')
# [END hypercomputer_gpu_train_ray_verl_a4x_get_head_pod]

if [ -z "${HEAD_POD}" ]; then
  echo "Error: No Ray head pod found in namespace ${NAMESPACE}." >&2
  kubectl get pods -n "${NAMESPACE}" || true
  exit 1
fi
echo "Ray head pod: ${HEAD_POD}"

echo "Copying runtime-env.yaml to ${HEAD_POD}:/tmp/submit/runtime-env.yaml..."
# [START hypercomputer_gpu_train_ray_verl_a4x_copy_runtime_env]
kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- mkdir -p /tmp/submit
kubectl cp -n "${NAMESPACE}" runtime-env.yaml "${HEAD_POD}:/tmp/submit/runtime-env.yaml" -c ray-head
# [END hypercomputer_gpu_train_ray_verl_a4x_copy_runtime_env]

echo "Submitting GRPO training job on Ray head pod..."
# [START hypercomputer_gpu_train_ray_verl_a4x_job_submit]
SUBMIT_OUT=$(kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- bash -c 'cd /tmp/submit && \
ray job submit --runtime-env runtime-env.yaml --no-wait -- \
  env PYTHONUNBUFFERED=1 python3 -m verl.trainer.main_ppo \
    algorithm.adv_estimator=grpo \
    data.train_files=/data/gsm8k/train.parquet \
    data.val_files=/data/gsm8k/test.parquet \
    data.train_batch_size=256 \
    data.max_prompt_length=512 \
    data.max_response_length=512 \
    data.filter_overlong_prompts=True \
    +data.apply_chat_template_kwargs.enable_thinking=False \
    actor_rollout_ref.model.path=/data/Qwen3.8-27B \
    actor_rollout_ref.actor.optim.lr=1e-5 \
    actor_rollout_ref.actor.ppo_mini_batch_size=256 \
    actor_rollout_ref.actor.ppo_micro_batch_size_per_gpu=8 \
    actor_rollout_ref.actor.use_kl_loss=True \
    actor_rollout_ref.actor.strategy=fsdp2 \
    actor_rollout_ref.actor.entropy_from_logits_with_chunking=True \
    actor_rollout_ref.actor.use_torch_compile=False \
    actor_rollout_ref.actor.fsdp_config.use_torch_compile=False \
    actor_rollout_ref.rollout.name=vllm \
    actor_rollout_ref.rollout.tensor_model_parallel_size=4 \
    actor_rollout_ref.rollout.gpu_memory_utilization=0.6 \
    actor_rollout_ref.rollout.enable_prefix_caching=False \
    actor_rollout_ref.rollout.n=8 \
    actor_rollout_ref.rollout.log_prob_micro_batch_size_per_gpu=8 \
    actor_rollout_ref.ref.log_prob_micro_batch_size_per_gpu=4 \
    actor_rollout_ref.ref.use_torch_compile=False \
    actor_rollout_ref.ref.fsdp_config.use_torch_compile=False \
    algorithm.kl_ctrl.kl_coef=0.001 \
    trainer.logger=console \
    trainer.val_before_train=False \
    trainer.n_gpus_per_node=4 \
    trainer.nnodes=4 \
    trainer.save_freq=10 \
    trainer.test_freq=10 \
    trainer.total_training_steps=10 \
    trainer.total_epochs=1 \
    trainer.default_local_dir=/data/verl/checkpoints')
echo "${SUBMIT_OUT}"
JOB_ID=$(echo "${SUBMIT_OUT}" | grep "submitted successfully" | awk -F"'" '{print $2}' || true)
# [END hypercomputer_gpu_train_ray_verl_a4x_job_submit]

if [ -z "${JOB_ID}" ]; then
  echo "Error: Failed to extract Job ID from submission output." >&2
  echo "Output was: ${SUBMIT_OUT}" >&2
  exit 1
fi
echo "Job submitted successfully. Job ID: ${JOB_ID}"

# Follow logs and monitor status until completion
FAIL_COUNT=0
while true; do
  STATUS=$(kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- python3 -c "
from ray.job_submission import JobSubmissionClient
try:
    client = JobSubmissionClient('http://127.0.0.1:8265')
    print(client.get_job_status('${JOB_ID}').value)
except Exception:
    pass
" 2>/dev/null || true)

  if [ -z "${STATUS}" ]; then
    echo "Unable to get job status. Retrying..."
    FAIL_COUNT=$((FAIL_COUNT + 1))
    if [ "${FAIL_COUNT}" -ge 12 ]; then
      echo "Error: Repeatedly failed to get job status. Exiting." >&2
      exit 1
    fi
    sleep 5
    continue
  fi
  FAIL_COUNT=0

  if [[ "${STATUS}" == "SUCCEEDED" || "${STATUS}" == "FAILED" || "${STATUS}" == "STOPPED" ]]; then
    echo "Job finished with status: ${STATUS}"
    kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- ray job logs "${JOB_ID}" || true
    if [[ "${STATUS}" == "FAILED" || "${STATUS}" == "STOPPED" ]]; then
      echo "Job execution failed with status: ${STATUS}" >&2
      exit 1
    fi
    echo "Job execution completed successfully."
    exit 0
  fi

  echo "Streaming logs (will restart if connection is lost)..."
  kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- ray job logs "${JOB_ID}" --follow || true
  sleep 5
done
