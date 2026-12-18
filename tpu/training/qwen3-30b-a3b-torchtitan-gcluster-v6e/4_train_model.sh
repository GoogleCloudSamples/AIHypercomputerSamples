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

# Ensure JobSet and Kueue controllers are ready before workload submission
kubectl wait --for=condition=Available --timeout=300s deployment/jobset-controller-manager -n jobset-system
kubectl wait --for=condition=Available --timeout=300s deployment/kueue-controller-manager -n kueue-system

echo "[$(date)] ==================== Uploading the Qwen3 tokenizer to Cloud Storage... ===================="
# The training job reads the tokenizer through the Cloud Storage FUSE mount at /job-logs
# [START hypercomputer_tpu_train_qwen3_30b_a3b_download_tokenizer]
mkdir -p ~/qwen3-tokenizer
for f in tokenizer.json tokenizer_config.json; do
  curl -fL -H "Authorization: Bearer ${HF_TOKEN:?}" \
    -o ~/qwen3-tokenizer/${f} \
    "https://huggingface.co/Qwen/Qwen3-30B-A3B/resolve/ad44e777bcd18fa416d9da3bd8f70d33ebb85d39/${f}"
done
gcloud storage cp ~/qwen3-tokenizer/* "${BASE_OUTPUT_DIR}/hf-assets/Qwen3-30B-A3B/"
# [END hypercomputer_tpu_train_qwen3_30b_a3b_download_tokenizer]

echo "[$(date)] ==================== Configuring the Qwen3-30B-A3B workload... ===================="
# [START hypercomputer_tpu_train_qwen3_30b_a3b_set_config]
export WORKLOAD_NAME="${CLUSTER_NAME}-qwen3"  # gcluster limits workload names to 28 characters
export EXTRA="--training.steps=30 \
  --training.num-tokens-per-microbatch-per-dp-rank=24576 \
  --training.num-tokens-per-train-step=1572864 \
  --parallelism.fsdp-reshard-after-forward=always \
  --tpu-config.use-scan-layers \
  --tpu-config.graph-trainer-memory-policy=full \
  --tpu-config.graph-trainer-fsdp-schedule=none \
  --tpu-config.fsdp-allreduce-slice-max-input-bytes=0 \
  --metrics.no-enable-moe-routing \
  --override.imports torchtitan.experiments.tpu.overrides.fused_loss.fused_loss_lm_head torchtitan.experiments.tpu.overrides.discarded_token_counter.tpu_discarded_token_counter \
  --tpu-config.graph-trainer-save-regions \
  --tpu-config.fsdp-allreduce-slice-parameter-patterns"
# [END hypercomputer_tpu_train_qwen3_30b_a3b_set_config]

echo "[$(date)] ==================== Submitting the training job ${WORKLOAD_NAME}... ===================="
# On the first submission, gcluster asks whether to create the default Kueue resources.
# The here-string answers "Y" so that the script runs unattended.
submit_rc=0
{
# [START hypercomputer_tpu_train_qwen3_30b_a3b_submit_job]
./gcluster job submit \
  --skip-prereqs \
  --await-job-completion \
  --mount "${BASE_OUTPUT_DIR};/job-logs;rw" \
  --name "${WORKLOAD_NAME}" \
  --cluster "${CLUSTER_NAME}" \
  --project "${PROJECT_ID}" \
  --location "${REGION}" \
  --restarts 0 \
  --compute-type v6e-64 \
  --topology "${TOPOLOGY}" \
  --num-slices 1 \
  --image "${WORKLOAD_IMAGE}" \
  --gke-disable-parallel-containers \
  --env=PYTHONUNBUFFERED=1 \
  --env=WORKERS_0_HOSTNAME="${WORKLOAD_NAME}-main-job-0-0.${WORKLOAD_NAME}" \
  --env=JAX_PLATFORMS= \
  --env=HF_TOKEN="${HF_TOKEN:?}" \
  --env="TORCHRUN_WORKLOAD_OVERRIDE=--dump-folder=/job-logs/${WORKLOAD_NAME} --metrics.save-tb-folder=tb --metrics.enable-tensorboard --debug.save-config-file=torchtitan_config.json --module=torchtitan.experiments.tpu.qwen3 --config=qwen3_moe_30b_fsdp_only_full_ac_benchmark --hf-assets-path=/job-logs/hf-assets/Qwen3-30B-A3B ${EXTRA}" \
  --command "torchrun --nnodes=${NNODES} --nproc_per_node=${NPROC_PER_NODE} --rdzv_backend=static --rdzv_endpoint=\${WORKERS_0_HOSTNAME}:29501 --node_rank=\${TPU_WORKER_ID} -m torchtitan.experiments.tpu.train \${TORCHRUN_WORKLOAD_OVERRIDE}"
# [END hypercomputer_tpu_train_qwen3_30b_a3b_submit_job]
} <<< "Y" || submit_rc=$?

echo "[$(date)] ==================== Checking the final status of ${WORKLOAD_NAME}... ===================="
leader_selector="jobset.sigs.k8s.io/jobset-name=${WORKLOAD_NAME},batch.kubernetes.io/job-completion-index=0,jobset.sigs.k8s.io/job-index=0"
# Wait up to 5 minutes for the JobSet status to report Completed or Failed
LIMIT=20
count=0
while true; do
  completed=$(kubectl get jobset "${WORKLOAD_NAME}" -o jsonpath='{.status.conditions[?(@.type=="Completed")].status}' 2>/dev/null || true)
  failed=$(kubectl get jobset "${WORKLOAD_NAME}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)

  if [ "${completed}" = "True" ]; then
    echo "[$(date)] JobSet ${WORKLOAD_NAME} completed."
    break
  fi

  if [ "${failed}" = "True" ] || [ "${count}" -ge "${LIMIT}" ] || \
     { [ "${submit_rc}" -ne 0 ] && ! kubectl get jobset "${WORKLOAD_NAME}" >/dev/null 2>&1; }; then
    echo "[$(date)] Error: JobSet ${WORKLOAD_NAME} did not complete successfully." >&2
    kubectl describe jobset "${WORKLOAD_NAME}" >&2 || true
    kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${WORKLOAD_NAME}" >&2 || true
    kubectl logs -l "${leader_selector}" -c workload-container --tail=200 >&2 || true
    exit 1
  fi

  sleep 15
  count=$((count + 1))
done

if [ "${submit_rc}" -ne 0 ]; then
  echo "[$(date)] Error: gcluster job submit exited with status ${submit_rc}." >&2
  exit "${submit_rc}"
fi

echo "[$(date)] ==================== Training job completed ===================="
