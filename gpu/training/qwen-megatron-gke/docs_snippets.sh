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

# [START hypercomputer_gpu_train_qwen_megatron_gke_auth]
gcloud auth login
# [END hypercomputer_gpu_train_qwen_megatron_gke_auth]

# [START hypercomputer_gpu_train_qwen_megatron_gke_auth_adc]
gcloud auth application-default login
# [END hypercomputer_gpu_train_qwen_megatron_gke_auth_adc]

# [START hypercomputer_gpu_train_qwen_megatron_gke_auth_quota_project]
if [ -f "${HOME}/.config/gcloud/application_default_credentials.json" ]; then
  gcloud auth application-default set-quota-project "${PROJECT_ID:?}"
fi
# [END hypercomputer_gpu_train_qwen_megatron_gke_auth_quota_project]

# [START hypercomputer_gpu_train_qwen_megatron_gke_download_manifests]
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/training/qwen-megatron-gke/qwen3-data-prep.yaml
curl -fLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/training/qwen-megatron-gke/qwen3-30b-a3b-pretrain-jobset.yaml
# [END hypercomputer_gpu_train_qwen_megatron_gke_download_manifests]

# Optional: Verify GPUDirect RDMA (gIB) bandwidth with the bundled 2-node NCCL test
# [START hypercomputer_gpu_train_qwen_megatron_gke_nccl_test]
NCCL_JOBSET="$(kubectl create -f cluster-toolkit/examples/gke-a4/nccl-jobset-example.yaml -o jsonpath='{.metadata.name}')" && \
  kubectl wait --for=condition=Completed "jobset/${NCCL_JOBSET}" --timeout=600s && \
  kubectl logs --tail=-1 -l "jobset.sigs.k8s.io/jobset-name=${NCCL_JOBSET},batch.kubernetes.io/job-completion-index=0" -c nccl | sed -n '/out-of-place/,$p'
# [END hypercomputer_gpu_train_qwen_megatron_gke_nccl_test]

# [START hypercomputer_gpu_train_qwen_megatron_gke_nccl_cleanup]
kubectl delete "jobset/${NCCL_JOBSET:?}" --ignore-not-found
# [END hypercomputer_gpu_train_qwen_megatron_gke_nccl_cleanup]

# Stream live per-iteration loss and throughput logs on global Rank 15 (use index=0 for checkpoint save progress)
# [START hypercomputer_gpu_train_qwen_megatron_gke_pretrain_logs_live]
kubectl logs -f --tail=-1 -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=1 -c megatron-bridge
# [END hypercomputer_gpu_train_qwen_megatron_gke_pretrain_logs_live]

# Stream live Node 0 logs while waiting for checkpoint resumption
# [START hypercomputer_gpu_train_qwen_megatron_gke_resume_logs_live]
kubectl logs -f --tail=-1 -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=0 -c megatron-bridge
# [END hypercomputer_gpu_train_qwen_megatron_gke_resume_logs_live]

# Verify saved dataset and checkpoint listings from /tmp/*.txt
# [START hypercomputer_gpu_train_qwen_megatron_gke_verify_dataset_grep]
grep -E "c4_qwen3_text_document\.(bin|idx)$" /tmp/training-dataset.txt
# [END hypercomputer_gpu_train_qwen_megatron_gke_verify_dataset_grep]

# [START hypercomputer_gpu_train_qwen_megatron_gke_verify_ckpt_root_grep]
grep -E "(latest_checkpointed_iteration\.txt|iter_00000(25|50)/)$" /tmp/checkpoint-root.txt
# [END hypercomputer_gpu_train_qwen_megatron_gke_verify_ckpt_root_grep]

# [START hypercomputer_gpu_train_qwen_megatron_gke_verify_ckpt_dirs_grep]
grep -c '\.distcp$' /tmp/checkpoint-iter25.txt /tmp/checkpoint-iter50.txt
grep -E "(run_config\.yaml|train_state\.pt)$" /tmp/checkpoint-iter25.txt /tmp/checkpoint-iter50.txt
# [END hypercomputer_gpu_train_qwen_megatron_gke_verify_ckpt_dirs_grep]

# [START hypercomputer_gpu_train_qwen_megatron_gke_download_tensorboard]
mkdir -p /tmp/tb-logs && \
  gcloud storage cp --recursive "gs://${CHECKPOINT_BUCKET:?}/${RUN_NAME:?}/tb-logs" /tmp/tb-logs
# [END hypercomputer_gpu_train_qwen_megatron_gke_download_tensorboard]

# [START hypercomputer_gpu_train_qwen_megatron_gke_launch_tensorboard]
python3 -m venv /tmp/tb-venv && \
  /tmp/tb-venv/bin/pip install tensorboard && \
  /tmp/tb-venv/bin/tensorboard --logdir /tmp/tb-logs --port 8080
# [END hypercomputer_gpu_train_qwen_megatron_gke_launch_tensorboard]
