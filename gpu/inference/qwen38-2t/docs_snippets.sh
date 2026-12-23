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

# [START hypercomputer_gpu_infer_qwen38_2t_auth]
gcloud auth login
# [END hypercomputer_gpu_infer_qwen38_2t_auth]

# [START hypercomputer_gpu_infer_qwen38_2t_auth_adc]
gcloud auth application-default login
# [END hypercomputer_gpu_infer_qwen38_2t_auth_adc]

# [START hypercomputer_gpu_infer_qwen38_2t_auth_quota_project]
gcloud auth application-default set-quota-project "${PROJECT_ID:?}"
# [END hypercomputer_gpu_infer_qwen38_2t_auth_quota_project]

# [START hypercomputer_gpu_infer_qwen38_2t_fetch_manifest]
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/gpu/inference/qwen38-2t/qwen3.8-2.4t-nvfp4-stage-weights-job.yaml
curl -fsSLO https://raw.githubusercontent.com/GoogleCloudSamples/AIHypercomputerSamples/refs/heads/main/gpu/inference/qwen38-2t/qwen3.8-2.4t-nvfp4-multihost-a4-gcsfuse.yaml
# [END hypercomputer_gpu_infer_qwen38_2t_fetch_manifest]

# [START hypercomputer_gpu_infer_qwen38_2t_stage_weights_logs]
(
  set -eo pipefail
  deadline=$((SECONDS + 7200))
  for container in download upload; do
    echo "Waiting for all four $container containers..."
    while true; do
      job=$(kubectl get job qwen3-8-2-4t-stage-weights -o json \
        --request-timeout=15s)
      uid=$(jq -er '
        if (.status.failedIndexes // "") != "" or
           any(.status.conditions[]?; .status == "True" and
             (.type == "Failed" or .type == "FailureTarget"))
        then error("Staging job failed") else .metadata.uid end
      ' <<< "$job")
      pods=$(kubectl get pods -l "batch.kubernetes.io/controller-uid=$uid" \
        --request-timeout=15s -o json | jq -r --arg c "$container" '
        [.items[] | select(.metadata.deletionTimestamp == null and
          .status.phase != "Failed") | select(any(
            (.status.initContainerStatuses + .status.containerStatuses)[]?;
            .name == $c and (.state.running or .state.terminated.exitCode == 0)
          ))] | select(map(.metadata.annotations[
            "batch.kubernetes.io/job-completion-index"
          ]) | sort == ["0", "1", "2", "3"]) | .[].metadata.name
      ')
      if (( SECONDS >= deadline )); then
        echo "Timed out waiting for $container logs." >&2
        exit 1
      fi
      if [[ -n "$pods" ]]; then break; fi
      if jq -e 'any(.status.conditions[]?;
          .type == "Complete" and .status == "True")' <<< "$job" >/dev/null
      then
        echo "Job complete, but not all four Pods are available." >&2
        exit 1
      fi
      sleep 5
    done
    xargs -n 1 -P 4 kubectl logs --prefix -f -c "$container" <<< "$pods"
  done
)
# [END hypercomputer_gpu_infer_qwen38_2t_stage_weights_logs]

# [START hypercomputer_gpu_infer_qwen38_2t_poll_ready]
_pods=""
for _i in $(seq 1 120); do
  _pods="$(kubectl get pods --no-headers -o custom-columns=":metadata.name" 2>/dev/null | grep "^qwen3-8-2-4t-a4-disagg" | sort || true)"
  if printf '%s\n' "${_pods}" | grep -q "frontend" && \
     printf '%s\n' "${_pods}" | grep -q "prefill-ldr" && \
     printf '%s\n' "${_pods}" | grep -q "prefill-wkr" && \
     printf '%s\n' "${_pods}" | grep -q "decode-ldr" && \
     printf '%s\n' "${_pods}" | grep -q "decode-wkr"; then
    break
  fi
  sleep 5
done
_ready_ok=1
if [ -z "${_pods}" ] || ! printf '%s\n' "${_pods}" | grep -q "frontend" || \
   ! printf '%s\n' "${_pods}" | grep -q "prefill-ldr" || ! printf '%s\n' "${_pods}" | grep -q "prefill-wkr" || \
   ! printf '%s\n' "${_pods}" | grep -q "decode-ldr" || ! printf '%s\n' "${_pods}" | grep -q "decode-wkr"; then
  echo "Timed out waiting for frontend, prefill, and decode pods to be created." >&2
  kubectl get pods >&2
  _ready_ok=0
else
  echo "Waiting for pods to be ready:"
  printf '  %s\n' "${_pods}"
  while IFS= read -r _pod; do
    [ -n "${_pod}" ] || continue
    if ! kubectl wait --for=condition=Ready "pod/${_pod}" --timeout=3600s; then
      echo "Pod ${_pod} failed to become Ready within 60 minutes!" >&2
      kubectl describe "pod/${_pod}" >&2
      kubectl logs "${_pod}" --all-containers --tail=200 >&2 || true
      _ready_ok=0
    fi
  done <<EOF
${_pods}
EOF
fi
[ "${_ready_ok}" -eq 1 ]
# [END hypercomputer_gpu_infer_qwen38_2t_poll_ready]

# [START hypercomputer_gpu_infer_qwen38_2t_stage_weights_verify]
gcloud storage ls "gs://${GCS_BUCKET:?}/hf_models/models--nvidia--qwen3_8-2_4t-a95b-nvfp4/*.safetensors" | wc -l
# [END hypercomputer_gpu_infer_qwen38_2t_stage_weights_verify]

# [START hypercomputer_gpu_infer_qwen38_2t_server_logs]
kubectl get pods
POD_NAME="YOUR_POD_NAME"
kubectl logs -f "${POD_NAME}"
# [END hypercomputer_gpu_infer_qwen38_2t_server_logs]

# [START hypercomputer_gpu_infer_qwen38_2t_server_logs_prefill]
PREFILL_POD="$(kubectl get pods --no-headers -o custom-columns=":metadata.name" | grep "^qwen3-8-2-4t-a4-disagg.*prefill-ldr" | head -n 1)"
kubectl logs -f -c main --tail=-1 "${PREFILL_POD:?prefill leader pod not found}"
# [END hypercomputer_gpu_infer_qwen38_2t_server_logs_prefill]

# [START hypercomputer_gpu_infer_qwen38_2t_server_logs_decode]
DECODE_POD="$(kubectl get pods --no-headers -o custom-columns=":metadata.name" | grep "^qwen3-8-2-4t-a4-disagg.*decode-ldr" | head -n 1)"
kubectl logs -f -c main --tail=-1 "${DECODE_POD:?decode leader pod not found}"
# [END hypercomputer_gpu_infer_qwen38_2t_server_logs_decode]

# [START hypercomputer_gpu_infer_qwen38_2t_port_forward]
kubectl port-forward svc/qwen3-8-2-4t-a4-disagg-frontend 8000:8000
# [END hypercomputer_gpu_infer_qwen38_2t_port_forward]
