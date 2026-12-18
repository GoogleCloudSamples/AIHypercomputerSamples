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

# [START hypercomputer_gpu_infer_llama3_405b_auth]
gcloud auth login
# [END hypercomputer_gpu_infer_llama3_405b_auth]

# [START hypercomputer_gpu_infer_llama3_405b_auth_adc]
gcloud auth application-default login
# [END hypercomputer_gpu_infer_llama3_405b_auth_adc]

# [START hypercomputer_gpu_infer_llama3_405b_auth_quota_project]
gcloud auth application-default set-quota-project "${PROJECT_ID:?}"
# [END hypercomputer_gpu_infer_llama3_405b_auth_quota_project]

# [START hypercomputer_gpu_infer_llama3_405b_fetch_manifest]
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/gpu/inference/llama3-405b/llama3.1-405b-stage-weights-job.yaml
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/gpu/inference/llama3-405b/llama3.1-405b-singlehost-a4-gcsfuse.yaml
# [END hypercomputer_gpu_infer_llama3_405b_fetch_manifest]

# [START hypercomputer_gpu_infer_llama3_405b_stage_weights_logs]
(
  _i=0
  while [ "${_i}" -lt 150 ]; do
    kubectl logs -l job-name=llama3-405b-stage-weights -c download --tail=1 >/dev/null 2>&1 && exit 0
    sleep 2
    _i=$((_i + 1))
  done
  echo "Error: timed out waiting for the download container logs." >&2
  exit 1
) && kubectl logs -f -l job-name=llama3-405b-stage-weights -c download --prefix
# [END hypercomputer_gpu_infer_llama3_405b_stage_weights_logs]

# [START hypercomputer_gpu_infer_llama3_405b_stage_weights_logs_upload]
(
  _i=0
  while [ "${_i}" -lt 300 ]; do
    kubectl logs -l job-name=llama3-405b-stage-weights -c upload --tail=1 >/dev/null 2>&1 && exit 0
    sleep 2
    _i=$((_i + 1))
  done
  echo "Error: timed out waiting for the upload container logs." >&2
  exit 1
) && kubectl logs -f -l job-name=llama3-405b-stage-weights -c upload --prefix
# [END hypercomputer_gpu_infer_llama3_405b_stage_weights_logs_upload]

# [START hypercomputer_gpu_infer_llama3_405b_stage_weights_verify]
gcloud storage ls "gs://${GCS_BUCKET:?}/hf_models/models--nvidia--llama-3_1-405b-instruct-fp8/*.safetensors" | wc -l
# [END hypercomputer_gpu_infer_llama3_405b_stage_weights_verify]

# [START hypercomputer_gpu_infer_llama3_405b_poll_ready]
(
  _i=0
  while [ "${_i}" -lt 120 ]; do
    frontend_pod=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-component-type=frontend" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
    prefill_pod=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-sub-component-type=prefill" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
    decode_pod=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-sub-component-type=decode" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
    if [[ -n "${frontend_pod}" && -n "${prefill_pod}" && -n "${decode_pod}" ]]; then
      break
    fi
    sleep 5
    _i=$((_i + 1))
  done
  if [[ -z "${frontend_pod:-}" || -z "${prefill_pod:-}" || -z "${decode_pod:-}" ]]; then
    echo "Error: timed out waiting for frontend, prefill, and decode Pods to be created." >&2
    exit 1
  fi
  echo "Created frontend/prefill/decode pods:"
  echo "  Frontend: ${frontend_pod}"
  echo "  Prefill:  ${prefill_pod}"
  echo "  Decode:   ${decode_pod}"
  echo ""
  echo "Waiting for pods to be ready..."
  kubectl wait --for=condition=Ready "pod/${frontend_pod}" "pod/${prefill_pod}" "pod/${decode_pod}" --timeout=3600s
)
# [END hypercomputer_gpu_infer_llama3_405b_poll_ready]

# [START hypercomputer_gpu_infer_llama3_405b_server_logs_prefill]
# monitor prefill pod
PREFILL_POD=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-sub-component-type=prefill" -o jsonpath='{.items[0].metadata.name}')
kubectl logs -f -c main --tail=-1 "${PREFILL_POD:?}"
# [END hypercomputer_gpu_infer_llama3_405b_server_logs_prefill]

# [START hypercomputer_gpu_infer_llama3_405b_server_logs_decode]
# monitor decode pod
DECODE_POD=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-sub-component-type=decode" -o jsonpath='{.items[0].metadata.name}')
kubectl logs -f -c main --tail=-1 "${DECODE_POD:?}"
# [END hypercomputer_gpu_infer_llama3_405b_server_logs_decode]

# [START hypercomputer_gpu_infer_llama3_405b_server_logs]
kubectl get pods
POD_NAME="YOUR_POD_NAME"
kubectl logs -f "${POD_NAME}"
# [END hypercomputer_gpu_infer_llama3_405b_server_logs]

# [START hypercomputer_gpu_infer_llama3_405b_port_forward]
kubectl port-forward svc/llama3-405b-a4-disagg-frontend 8000:8000
# [END hypercomputer_gpu_infer_llama3_405b_port_forward]

# [START hypercomputer_gpu_infer_llama3_405b_verify_cleanup]
gcloud container clusters list --project="${PROJECT_ID:?}" --filter="name=${CLUSTER_NAME:?}"
gcloud storage buckets list --project="${PROJECT_ID:?}" --filter="name=${GCS_BUCKET:?}"
gcloud compute networks list --project="${PROJECT_ID:?}" --filter="name~^${CLUSTER_NAME:?}-net-0$"
# [END hypercomputer_gpu_infer_llama3_405b_verify_cleanup]
