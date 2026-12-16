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
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
_aihc_require_env "qwen-megatron-gke" && \
  gcloud auth application-default set-quota-project "${PROJECT_ID}"
# [END hypercomputer_gpu_train_qwen_megatron_gke_auth_quota_project]

# [START hypercomputer_gpu_train_qwen_megatron_gke_download_manifests]
SAMPLES_REF="${SAMPLES_REF:-main}"
curl -fLO "https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/${SAMPLES_REF}/gpu/training/qwen-megatron-gke/qwen3-data-prep.yaml"
curl -fLO "https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/${SAMPLES_REF}/gpu/training/qwen-megatron-gke/qwen3-30b-a3b-pretrain-jobset.yaml"
# [END hypercomputer_gpu_train_qwen_megatron_gke_download_manifests]

# Optional (run from the cluster-toolkit/ directory): Verify GPUDirect RDMA (gIB) bandwidth with the bundled 2-node NCCL test
# [START hypercomputer_gpu_train_qwen_megatron_gke_nccl_test]
NCCL_JOBSET="$(kubectl create -f examples/gke-a4/nccl-jobset-example.yaml -o jsonpath='{.metadata.name}')" && \
  kubectl wait --for=condition=Completed "jobset/${NCCL_JOBSET}" --timeout=600s && \
  kubectl logs --tail=-1 -l "jobset.sigs.k8s.io/jobset-name=${NCCL_JOBSET},batch.kubernetes.io/job-completion-index=0"
# [END hypercomputer_gpu_train_qwen_megatron_gke_nccl_test]

# After inspecting the NCCL busbw output, delete the JobSet to release Kueue quota
# [START hypercomputer_gpu_train_qwen_megatron_gke_nccl_cleanup]
if [ -n "${NCCL_JOBSET:-}" ]; then
  kubectl delete "jobset/${NCCL_JOBSET}" --ignore-not-found
else
  kubectl delete jobset -l kueue.x-k8s.io/queue-name=a4 --ignore-not-found
fi
# [END hypercomputer_gpu_train_qwen_megatron_gke_nccl_cleanup]

# Stream live per-iteration loss and throughput logs on global Rank 15 (use index=0 for checkpoint save progress)
# [START hypercomputer_gpu_train_qwen_megatron_gke_pretrain_logs_live]
kubectl logs -f --tail=-1 -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=1 -c megatron-bridge
# [END hypercomputer_gpu_train_qwen_megatron_gke_pretrain_logs_live]

# Stream live Node 0 logs while waiting for checkpoint resumption
# [START hypercomputer_gpu_train_qwen_megatron_gke_resume_logs_live]
kubectl logs -f --tail=-1 -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=0 -c megatron-bridge
# [END hypercomputer_gpu_train_qwen_megatron_gke_resume_logs_live]
