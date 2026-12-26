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

echo "[$(date)] ==================== Configuring GCS bucket gs://${GCS_BUCKET} for model weights... ===================="
if ! gcloud storage buckets describe "gs://${GCS_BUCKET}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://${GCS_BUCKET}" \
      --default-storage-class=STANDARD \
      --project="${PROJECT_ID}" \
      --location="${REGION}" \
      --uniform-bucket-level-access
fi

# [START hypercomputer_gpu_infer_llama3_405b_create_weights_bucket]
GSA=$(kubectl get sa workload-identity-k8s-sa -o jsonpath='{.metadata.annotations.iam\.gke\.io/gcp-service-account}')
: "${GSA:?workload-identity-k8s-sa is missing the iam.gke.io/gcp-service-account annotation}" && \
gcloud storage buckets add-iam-policy-binding "gs://${GCS_BUCKET:?}" \
    --member="serviceAccount:${GSA}" \
    --role="roles/storage.objectUser"
# [END hypercomputer_gpu_infer_llama3_405b_create_weights_bucket]
[ "$?" -eq 0 ] || exit 1

echo "[$(date)] ==================== Staging Llama 3.1 405B model weights to gs://${GCS_BUCKET}... ===================="
# [START hypercomputer_gpu_infer_llama3_405b_stage_weights]
: "${GCS_BUCKET:?}" && \
kubectl delete job llama3-405b-stage-weights --ignore-not-found && \
envsubst '${GCS_BUCKET}' < llama3.1-405b-stage-weights-job.yaml | kubectl apply -f - &&
# [START_EXCLUDE silent]
(
  _i=0
  while [ "${_i}" -lt 720 ]; do
    if _conds="$(kubectl get job llama3-405b-stage-weights -o jsonpath='{.status.conditions[?(@.status=="True")].type}' 2>/dev/null)"; then
      case "${_conds}" in
        *Complete*) exit 0 ;;
        *Failed*)
          echo "Error: job/llama3-405b-stage-weights failed." >&2
          kubectl describe job llama3-405b-stage-weights >&2
          exit 1
          ;;
      esac
    fi
    sleep 10
    _i=$((_i + 1))
  done
  echo "Error: timed out after 2h waiting for job/llama3-405b-stage-weights." >&2
  exit 1
) &&
# [END_EXCLUDE]
kubectl wait --for=condition=complete job/llama3-405b-stage-weights --timeout=7200s
# [END hypercomputer_gpu_infer_llama3_405b_stage_weights]
[ "$?" -eq 0 ] || exit 1

shards="$( (gcloud storage ls "gs://${GCS_BUCKET}/hf_models/models--nvidia--llama-3_1-405b-instruct-fp8/*.safetensors" 2>/dev/null || true) | wc -l | tr -d ' ')"
if [ "${shards}" -ne 86 ]; then
  echo "Error: found ${shards}/86 safetensors shards in gs://${GCS_BUCKET}/hf_models/models--nvidia--llama-3_1-405b-instruct-fp8." >&2
  exit 1
fi
echo "Verified ${shards} safetensors shards in gs://${GCS_BUCKET}."

# [START hypercomputer_gpu_infer_llama3_405b_stage_weights_delete_job]
kubectl delete job llama3-405b-stage-weights --ignore-not-found
# [END hypercomputer_gpu_infer_llama3_405b_stage_weights_delete_job]

echo "[$(date)] ==================== Deploying Llama 3.1 405B PD-disaggregated server... ===================="
# [START hypercomputer_gpu_infer_llama3_405b_deploy]
: "${GCS_BUCKET:?}" && \
envsubst '${GCS_BUCKET}' < llama3.1-405b-singlehost-a4-gcsfuse.yaml | kubectl apply -f -
# [END hypercomputer_gpu_infer_llama3_405b_deploy]
[ "$?" -eq 0 ] || exit 1

echo "Waiting for Llama 3.1 405B frontend, prefill, and decode pods to be created..."
timeout=600
elapsed=0
while true; do
  # [START hypercomputer_gpu_infer_llama3_405b_pods_definition]
  frontend_pod=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-component-type=frontend" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  prefill_pod=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-sub-component-type=prefill" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  decode_pod=$(kubectl get pods --field-selector=status.phase!=Failed,status.phase!=Succeeded -l "nvidia.com/dynamo-sub-component-type=decode" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  # [END hypercomputer_gpu_infer_llama3_405b_pods_definition]
  if [[ -n "${frontend_pod}" && -n "${prefill_pod}" && -n "${decode_pod}" ]]; then
    break
  fi
  if [[ "${elapsed}" -ge "${timeout}" ]]; then
    echo "Timeout waiting for llama3-405b-a4-disagg pods to be created!" >&2
    kubectl get pods >&2
    exit 1
  fi
  sleep 5
  elapsed=$((elapsed + 5))
done

echo "Created pods:"
echo "  Frontend: ${frontend_pod}"
echo "  Prefill:  ${prefill_pod}"
echo "  Decode:   ${decode_pod}"

echo "Waiting for prefill and decode pods to enter Running phase..."
for pod in "${frontend_pod}" "${prefill_pod}" "${decode_pod}"; do
  if ! kubectl wait --for=jsonpath='{.status.phase}'=Running "pod/${pod}" --timeout=1800s; then
    echo "Pod ${pod} failed to enter Running phase within 30 minutes!" >&2
    kubectl describe "pod/${pod}" >&2
    exit 1
  fi
done

echo "Streaming decode pod logs while waiting for all pods to become Ready..."
kubectl logs -f "${decode_pod}" &
log_pid=$!

cleanup_logs() {
  kill "${log_pid}" 2>/dev/null || true
}
trap cleanup_logs EXIT

# [START hypercomputer_gpu_infer_llama3_405b_deploy_wait]
for pod in "${frontend_pod}" "${prefill_pod}" "${decode_pod}"; do
  if ! kubectl wait --for=condition=Ready "pod/${pod}" --timeout=3600s; then
    echo "Pod ${pod} failed to become Ready within 60 minutes!" >&2
    kubectl describe "pod/${pod}" >&2
    kubectl logs "${pod}" --tail=200 >&2 || true
    exit 1
  fi
done
# [END hypercomputer_gpu_infer_llama3_405b_deploy_wait]

echo "[$(date)] ==================== Llama 3.1 405B deployment is Ready! ===================="
