#!/usr/bin/env bash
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

TPU_TYPE="${TPU_TYPE:-v7x}"

if [ "${TPU_TYPE}" = "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_workload]
_aihc_cleanup_workloads() {
  local _pvcs _pvc _err=0
  if ! kubectl cluster-info >/dev/null 2>&1; then
    echo "Cluster is unreachable or already deleted; skipping Kubernetes workload cleanup."
    return 0
  fi
  kubectl delete lws sglang-tpu-prefill sglang-tpu-decode --ignore-not-found || _err=1
  kubectl delete deployment sglang-router --ignore-not-found || _err=1
  kubectl delete service sglang-prefill-service sglang-decode-service sglang-service --ignore-not-found || _err=1
  kubectl wait --for=delete pod -l 'app in (sglang-prefill,sglang-decode,sglang-router)' --timeout=300s 2>/dev/null || true
  _pvcs="$(kubectl get pvc -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E '^sglang-tpu-(prefill|decode)-' || true)"
  if [ -n "${_pvcs}" ]; then
    while IFS= read -r _pvc; do
      [ -n "${_pvc}" ] || continue
      echo "Waiting for ephemeral Hyperdisk PVC ${_pvc} to finish deleting..."
      kubectl wait --for=delete "pvc/${_pvc}" --timeout=300s || _err=1
    done <<EOF
${_pvcs}
EOF
  fi
  if [ "${_err}" -ne 0 ]; then
    printf 'Error: ephemeral Hyperdisk PVCs did not finish deleting; verify with `kubectl get pvc` before deleting node pools to avoid orphaned disks.\n' >&2
    return 1
  fi
  kubectl delete storageclass hyperdisk-balanced-tpu --ignore-not-found || _err=1
  kubectl delete secret hf-secret --ignore-not-found || _err=1
  return "${_err}"
}
_aihc_cleanup_workloads
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_workload]
elif [ "${TPU_TYPE}" = "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_workload_v6e]
_aihc_cleanup_workloads() {
  local _pvcs _pvc _err=0
  if ! kubectl cluster-info >/dev/null 2>&1; then
    echo "Cluster is unreachable or already deleted; skipping Kubernetes workload cleanup."
    return 0
  fi
  kubectl delete lws sglang-tpu-prefill sglang-tpu-decode --ignore-not-found || _err=1
  kubectl delete deployment sglang-router --ignore-not-found || _err=1
  kubectl delete service sglang-prefill-service sglang-decode-service sglang-service --ignore-not-found || _err=1
  kubectl wait --for=delete pod -l 'app in (sglang-prefill,sglang-decode,sglang-router)' --timeout=300s 2>/dev/null || true
  _pvcs="$(kubectl get pvc -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -E '^sglang-tpu-(prefill|decode)-' || true)"
  if [ -n "${_pvcs}" ]; then
    while IFS= read -r _pvc; do
      [ -n "${_pvc}" ] || continue
      echo "Waiting for ephemeral Hyperdisk PVC ${_pvc} to finish deleting..."
      kubectl wait --for=delete "pvc/${_pvc}" --timeout=300s || _err=1
    done <<EOF
${_pvcs}
EOF
  fi
  if [ "${_err}" -ne 0 ]; then
    printf 'Error: ephemeral Hyperdisk PVCs did not finish deleting; verify with `kubectl get pvc` before deleting node pools to avoid orphaned disks.\n' >&2
    return 1
  fi
  kubectl delete storageclass hyperdisk-balanced-tpu --ignore-not-found || _err=1
  kubectl delete secret hf-secret --ignore-not-found || _err=1
  return "${_err}"
}
_aihc_cleanup_workloads
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_workload_v6e]
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}" >&2
  exit 1
fi

if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${HOME}/.config/aihypercomputer/qwen3-coder-${TPU_TYPE}.env" ]; then
  . "${HOME}/.config/aihypercomputer/qwen3-coder-${TPU_TYPE}.env"
fi

if [ -n "${PROJECT_ID:-}" ] && [ -n "${REGION:-}" ] && [ -n "${CLUSTER_NAME:-}" ]; then
  echo "Waiting for any running GKE cluster operations to finish..."
  while gcloud container operations list --project="${PROJECT_ID}" --location="${REGION}" --filter="status=RUNNING AND targetLink:${CLUSTER_NAME}" --format="value(name)" 2>/dev/null | grep -q .; do
    sleep 10
  done
fi

if [ "${TPU_TYPE}" = "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _slug _f _best=""
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    for _slug in "$@"; do
      _f="${HOME}/.config/aihypercomputer/${_slug}.env"
      if [ -f "${_f}" ] && { [ -z "${_best}" ] || [ "${_f}" -nt "${_best}" ]; }; then
        _best="${_f}"
      fi
    done
    if [ -n "${_best}" ]; then . "${_best}"; fi
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Set up environment variables) first.\n' >&2
    return 1
  fi
}
_aihc_cleanup_cluster_v7x() {
  local _err=0 _pool _desc_err
  export WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-2x2x2-policy}"
  for _pool in tpu7x-pool-0 tpu7x-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      gcloud container node-pools delete "${_pool}" \
          --cluster="${CLUSTER_NAME}" \
          --location="${REGION}" \
          --project="${PROJECT_ID}" \
          --quiet || _err=1
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          echo "Node pool ${_pool} not found; skipping."
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          ;;
      esac
    fi
  done
  if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" \
      --location="${REGION}" \
      --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    gcloud container clusters delete "${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" \
        --quiet || _err=1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        echo "Cluster ${CLUSTER_NAME} not found; skipping."
        ;;
      *)
        printf 'Error checking cluster %s:\n%s\n' "${CLUSTER_NAME}" "${_desc_err}" >&2
        _err=1
        ;;
    esac
  fi
  if _desc_err="$(gcloud compute resource-policies describe "${WORKLOAD_POLICY_NAME}" \
      --region="${REGION}" \
      --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    gcloud compute resource-policies delete "${WORKLOAD_POLICY_NAME}" \
        --region="${REGION}" \
        --project="${PROJECT_ID}" \
        --quiet || _err=1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        echo "Workload policy ${WORKLOAD_POLICY_NAME} not found; skipping."
        ;;
      *)
        printf 'Error checking workload policy %s:\n%s\n' "${WORKLOAD_POLICY_NAME}" "${_desc_err}" >&2
        _err=1
        ;;
    esac
  fi
  return "${_err}"
}
_aihc_require_env "qwen3-coder-v7x" && _aihc_cleanup_cluster_v7x
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster]
[ $? -eq 0 ] || exit 1
elif [ "${TPU_TYPE}" = "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster_v6e]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _slug _f _best=""
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    for _slug in "$@"; do
      _f="${HOME}/.config/aihypercomputer/${_slug}.env"
      if [ -f "${_f}" ] && { [ -z "${_best}" ] || [ "${_f}" -nt "${_best}" ]; }; then
        _best="${_f}"
      fi
    done
    if [ -n "${_best}" ]; then . "${_best}"; fi
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Set up environment variables) first.\n' >&2
    return 1
  fi
}
_aihc_cleanup_cluster_v6e() {
  local _err=0 _pool _desc_err
  for _pool in tpu-v6e-pool-0 tpu-v6e-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      gcloud container node-pools delete "${_pool}" \
          --cluster="${CLUSTER_NAME}" \
          --location="${REGION}" \
          --project="${PROJECT_ID}" \
          --quiet || _err=1
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          echo "Node pool ${_pool} not found; skipping."
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          ;;
      esac
    fi
  done
  if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" \
      --location="${REGION}" \
      --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    gcloud container clusters delete "${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" \
        --quiet || _err=1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        echo "Cluster ${CLUSTER_NAME} not found; skipping."
        ;;
      *)
        printf 'Error checking cluster %s:\n%s\n' "${CLUSTER_NAME}" "${_desc_err}" >&2
        _err=1
        ;;
    esac
  fi
  return "${_err}"
}
_aihc_require_env "qwen3-coder-v6e" && _aihc_cleanup_cluster_v6e
# [END hypercomputer_tpu_infer_qwen3_coder_cleanup_cluster_v6e]
[ $? -eq 0 ] || exit 1
fi
