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

set -uo pipefail
ERR=0

if [ "${TPU_TYPE}" == "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_workload]
_err=0
kubectl delete lws sglang-tpu-prefill sglang-tpu-decode --ignore-not-found || _err=1
kubectl delete deployment sglang-router --ignore-not-found || _err=1
kubectl delete service sglang-prefill-service sglang-decode-service sglang-service --ignore-not-found || _err=1
_pvcs="$(kubectl get pvc -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E '^sglang-tpu-(prefill|decode)-' || true)"
if [ -n "${_pvcs}" ]; then
  while IFS= read -r _pvc; do
    [ -n "${_pvc}" ] || continue
    kubectl wait --for=delete "pvc/${_pvc}" --timeout=300s || _err=1
  done <<PVCEOF
${_pvcs}
PVCEOF
fi
if [ "${_err}" -eq 0 ]; then
  kubectl delete storageclass hyperdisk-balanced-tpu --ignore-not-found || _err=1
fi
kubectl delete secret hf-secret --ignore-not-found || _err=1
[ "${_err}" -eq 0 ]
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_workload]
[ "${_err}" -eq 0 ] || ERR=1
elif [ "${TPU_TYPE}" == "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_workload_v6e]
_err=0
kubectl delete lws sglang-tpu-prefill sglang-tpu-decode --ignore-not-found || _err=1
kubectl delete deployment sglang-router --ignore-not-found || _err=1
kubectl delete service sglang-prefill-service sglang-decode-service sglang-service --ignore-not-found || _err=1
_pvcs="$(kubectl get pvc -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E '^sglang-tpu-(prefill|decode)-' || true)"
if [ -n "${_pvcs}" ]; then
  while IFS= read -r _pvc; do
    [ -n "${_pvc}" ] || continue
    kubectl wait --for=delete "pvc/${_pvc}" --timeout=300s || _err=1
  done <<PVCEOF
${_pvcs}
PVCEOF
fi
if [ "${_err}" -eq 0 ]; then
  kubectl delete storageclass hyperdisk-balanced-tpu --ignore-not-found || _err=1
fi
kubectl delete secret hf-secret --ignore-not-found || _err=1
[ "${_err}" -eq 0 ]
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_workload_v6e]
[ "${_err}" -eq 0 ] || ERR=1
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}"
  exit 1
fi

echo "Waiting for any running GKE cluster operations to finish..."
OPS_DEADLINE=$((SECONDS + 1800))
while gcloud container operations list --project="${PROJECT_ID:?}" --location="${REGION:?}" --filter="status=RUNNING AND targetLink ~ \"clusters/${CLUSTER_NAME:?}(/|$)\"" --format="value(name)" 2>/dev/null | grep -q .; do
  if [ "${SECONDS}" -ge "${OPS_DEADLINE}" ]; then
    echo "Error: timed out after 1800s waiting for running GKE operations." >&2
    ERR=1
    break
  fi
  sleep 10
done

if [ "${TPU_TYPE}" == "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster]
gcloud container node-pools delete tpu7x-pool-0 \
    --cluster="${CLUSTER_NAME:?}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet

gcloud container node-pools delete tpu7x-pool-1 \
    --cluster="${CLUSTER_NAME:?}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet

gcloud container clusters delete "${CLUSTER_NAME:?}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet

gcloud compute resource-policies delete "${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-2x2x2-policy}" \
    --region="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster]
[ "$?" -eq 0 ] || ERR=1
elif [ "${TPU_TYPE}" == "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster_v6e]
gcloud container node-pools delete tpu-v6e-pool-0 \
    --cluster="${CLUSTER_NAME:?}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet

gcloud container node-pools delete tpu-v6e-pool-1 \
    --cluster="${CLUSTER_NAME:?}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet

gcloud container clusters delete "${CLUSTER_NAME:?}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}" \
    --quiet
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster_v6e]
[ "$?" -eq 0 ] || ERR=1
fi
DESCRIBE_OUT=""
if DESCRIBE_OUT="$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" 2>&1)"; then
  echo "Error: cluster ${CLUSTER_NAME} still exists after cleanup." >&2
  ERR=1
elif ! printf '%s' "${DESCRIBE_OUT}" | grep -qiE 'NOT_FOUND|Not found'; then
  echo "Error: failed to verify deletion of cluster ${CLUSTER_NAME}: ${DESCRIBE_OUT}" >&2
  ERR=1
fi
exit "${ERR}"
