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

# [START hypercomputer_gpu_infer_deepseek_r1_auth]
gcloud auth login
# [END hypercomputer_gpu_infer_deepseek_r1_auth]

# [START hypercomputer_gpu_infer_deepseek_r1_auth_adc]
gcloud auth application-default login
# [END hypercomputer_gpu_infer_deepseek_r1_auth_adc]

# [START hypercomputer_gpu_infer_deepseek_r1_auth_quota_project]
gcloud auth application-default set-quota-project "${PROJECT_ID:?}"
# [END hypercomputer_gpu_infer_deepseek_r1_auth_quota_project]

# [START hypercomputer_gpu_infer_deepseek_r1_download_manifests]
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/inference/deepseek-r1-gcluster/download_model.yaml
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/inference/deepseek-r1-gcluster/deepseek_r1_server.yaml
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/main/gpu/inference/deepseek-r1-gcluster/deepseek_r1_8k_1k.yaml
# [END hypercomputer_gpu_infer_deepseek_r1_download_manifests]

# [START hypercomputer_gpu_infer_deepseek_r1_toolkit_help]
./gcluster --help
# [END hypercomputer_gpu_infer_deepseek_r1_toolkit_help]

# [START hypercomputer_gpu_infer_deepseek_r1_download_job_logs]
(
  _i=0
  while [ "${_i}" -lt 60 ]; do
    kubectl get pod -l job-name=download-deepseek-r1 -o name 2>/dev/null | grep -q . && exit 0
    sleep 5
    _i=$((_i + 1))
  done
  echo "Error: timed out waiting for the download Pod to be created." >&2
  exit 1
) && kubectl wait --for=condition=Ready pod -l job-name=download-deepseek-r1 --timeout=600s && \
  kubectl logs -f job/download-deepseek-r1
# [END hypercomputer_gpu_infer_deepseek_r1_download_job_logs]

# Confirm all 163 safetensors shards are in the bucket
# [START hypercomputer_gpu_infer_deepseek_r1_verify_model]
gcloud storage ls "gs://${MODEL_BUCKET:?}/DeepSeek-R1/*.safetensors" | wc -l
# [END hypercomputer_gpu_infer_deepseek_r1_verify_model]

# [START hypercomputer_gpu_infer_deepseek_r1_server_wait]
(
  _i=0
  while [ "${_i}" -lt 60 ]; do
    kubectl get pod -l app=vllm-r1,role=leader -o name 2>/dev/null | grep -q . && \
      kubectl get pod -l app=vllm-r1,role=worker -o name 2>/dev/null | grep -q . && exit 0
    sleep 5
    _i=$((_i + 1))
  done
  echo "Error: timed out waiting for the leader and worker Pods to be created." >&2
  exit 1
) && kubectl wait --for=condition=Ready pod -l jobset.sigs.k8s.io/jobset-name=vllm-r1 --timeout=1200s
# [END hypercomputer_gpu_infer_deepseek_r1_server_wait]

# [START hypercomputer_gpu_infer_deepseek_r1_server_logs]
kubectl logs -l jobset.sigs.k8s.io/replicatedjob-name=leader -c vllm-leader -f --tail=-1
# [END hypercomputer_gpu_infer_deepseek_r1_server_logs]

# [START hypercomputer_gpu_infer_deepseek_r1_server_logs_worker]
kubectl logs -l jobset.sigs.k8s.io/replicatedjob-name=worker -c vllm-worker -f --tail=-1
# [END hypercomputer_gpu_infer_deepseek_r1_server_logs_worker]

# [START hypercomputer_gpu_infer_deepseek_r1_port_forward]
kubectl port-forward service/vllm-r1-leader 8080:8080 &
PF_PID=$!
(
  _i=0
  while [ "${_i}" -lt 30 ]; do
    curl -sf http://localhost:8080/health >/dev/null && exit 0
    kill -0 "${PF_PID}" 2>/dev/null || { echo "Error: port-forward exited unexpectedly." >&2; exit 1; }
    sleep 1
    _i=$((_i + 1))
  done
  echo "Error: timed out waiting for port-forward on localhost:8080." >&2
  exit 1
)
# [END hypercomputer_gpu_infer_deepseek_r1_port_forward]

# [START hypercomputer_gpu_infer_deepseek_r1_port_forward_stop]
kill "${PF_PID:?}"
# [END hypercomputer_gpu_infer_deepseek_r1_port_forward_stop]

# [START hypercomputer_gpu_infer_deepseek_r1_text_request]
kubectl exec job/vllm-r1-leader-0 -c vllm-leader -- \
  curl -fsS http://localhost:8080/v1/chat/completions \
    -H "Content-Type: application/json" \
    -d '{
        "model": "deepseek-ai/DeepSeek-R1",
        "messages": [
            {"role": "user", "content": "Explain tensor parallelism in one sentence."}
        ],
        "max_tokens": 512,
        "temperature": 0.6
    }'
# [END hypercomputer_gpu_infer_deepseek_r1_text_request]

# [START hypercomputer_gpu_infer_deepseek_r1_benchmark_8k_1k_logs]
(
  _i=0
  while [ "${_i}" -lt 60 ]; do
    kubectl get pod vllm-bench-8k-1k -o name 2>/dev/null | grep -q . && exit 0
    sleep 5
    _i=$((_i + 1))
  done
  echo "Error: timed out waiting for pod/vllm-bench-8k-1k to be created." >&2
  exit 1
) && kubectl wait --for=condition=Ready pod/vllm-bench-8k-1k --timeout=600s && \
  kubectl logs -f vllm-bench-8k-1k -c benchmark
# [END hypercomputer_gpu_infer_deepseek_r1_benchmark_8k_1k_logs]

# [START hypercomputer_gpu_infer_deepseek_r1_verify_cleanup]
gcloud container clusters list --project="${PROJECT_ID:?}" --filter="name=${CLUSTER_NAME:?}"
gcloud storage buckets list --project="${PROJECT_ID:?}" --filter="name~'^(${MODEL_BUCKET:?}|${TERRAFORM_BUCKET:?})$'"
gcloud compute networks list --project="${PROJECT_ID:?}" --filter="name~^${CLUSTER_NAME:?}-net-0$"
# [END hypercomputer_gpu_infer_deepseek_r1_verify_cleanup]
