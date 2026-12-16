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

# Preflight checks: required CLIs, core variables, and default VPC network.
for _cmd in gcloud kubectl envsubst; do
  if ! command -v "${_cmd}" >/dev/null 2>&1; then
    printf "Error: required tool '%s' is not installed or not in PATH.\n" "${_cmd}" >&2
    exit 1
  fi
done
for _var in CLUSTER_NAME PROJECT_ID REGION ZONE; do
  if [ -z "$(printenv "${_var}" 2>/dev/null || true)" ]; then
    printf "Error: %s is not set. Source 0_env.sh first.\n" "${_var}" >&2
    exit 1
  fi
done
if ! gcloud compute networks describe default --project="${PROJECT_ID}" >/dev/null 2>&1; then
  printf "Error: VPC network 'default' not found in project '%s' (or compute.googleapis.com is not enabled).\n" "${PROJECT_ID}" >&2
  printf "Enable compute.googleapis.com or pass --network/--subnetwork to gcloud container clusters create.\n" >&2
  exit 1
fi

# [START hypercomputer_tpu_infer_qwen3_coder_create_cluster]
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
_aihc_require_env "qwen3-coder-v7x" "qwen3-coder-v6e" && {
  if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" \
      --location="${REGION}" \
      --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    echo "Cluster ${CLUSTER_NAME} already exists; skipping creation."
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        gcloud container clusters create "${CLUSTER_NAME}" \
          --project="${PROJECT_ID}" \
          --location="${REGION}" \
          --machine-type=e2-standard-4
        ;;
      *)
        printf 'Error checking cluster %s:\n%s\n' "${CLUSTER_NAME}" "${_desc_err}" >&2
        false
        ;;
    esac
  fi
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_cluster]
[ $? -eq 0 ] || exit 1

if [ "${TPU_TYPE}" = "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_workload_policy]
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
_aihc_require_env "qwen3-coder-v7x" && {
  export WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-2x2x2-policy}"
  if _desc_err="$(gcloud compute resource-policies describe "${WORKLOAD_POLICY_NAME}" \
      --region="${REGION}" \
      --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    echo "Workload policy ${WORKLOAD_POLICY_NAME} already exists; skipping creation."
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        gcloud compute resource-policies create workload-policy "${WORKLOAD_POLICY_NAME}" \
            --type=HIGH_THROUGHPUT \
            --accelerator-topology=2x2x2 \
            --project="${PROJECT_ID}" \
            --region="${REGION}"
        ;;
      *)
        printf 'Error checking workload policy %s:\n%s\n' "${WORKLOAD_POLICY_NAME}" "${_desc_err}" >&2
        false
        ;;
    esac
  fi
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_workload_policy]
[ $? -eq 0 ] || exit 1

if [ "${USE_FLEX_START:-false}" = "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_flex_start]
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
_aihc_require_env "qwen3-coder-v7x" && {
  export WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-2x2x2-policy}"
  _err=0
  for _pool in tpu7x-pool-0 tpu7x-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Node pool ${_pool} already exists; skipping creation."
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          gcloud container node-pools create "${_pool}" \
              --cluster="${CLUSTER_NAME}" \
              --location="${REGION}" \
              --node-locations="${ZONE}" \
              --machine-type=tpu7x-standard-4t \
              --placement-policy="${WORKLOAD_POLICY_NAME}" \
              --project="${PROJECT_ID}" \
              --reservation-affinity=none \
              --enable-autoscaling \
              --num-nodes=0 \
              --min-nodes=0 \
              --max-nodes=2 \
              --flex-start || { _err=1; break; }
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          break
          ;;
      esac
    fi
  done
  [ "${_err}" -eq 0 ]
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_flex_start]
[ $? -eq 0 ] || exit 1
elif [ "${USE_SPOT:-false}" = "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_spot]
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
_aihc_require_env "qwen3-coder-v7x" && {
  export WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-2x2x2-policy}"
  _err=0
  for _pool in tpu7x-pool-0 tpu7x-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Node pool ${_pool} already exists; skipping creation."
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          gcloud container node-pools create "${_pool}" \
              --cluster="${CLUSTER_NAME}" \
              --location="${REGION}" \
              --node-locations="${ZONE}" \
              --machine-type=tpu7x-standard-4t \
              --num-nodes=2 \
              --placement-policy="${WORKLOAD_POLICY_NAME}" \
              --project="${PROJECT_ID}" \
              --spot || { _err=1; break; }
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          break
          ;;
      esac
    fi
  done
  [ "${_err}" -eq 0 ]
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_spot]
[ $? -eq 0 ] || exit 1
else
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools]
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
_aihc_require_env "qwen3-coder-v7x" && {
  export WORKLOAD_POLICY_NAME="${WORKLOAD_POLICY_NAME:-${CLUSTER_NAME}-2x2x2-policy}"
  _err=0
  for _pool in tpu7x-pool-0 tpu7x-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Node pool ${_pool} already exists; skipping creation."
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          gcloud container node-pools create "${_pool}" \
              --cluster="${CLUSTER_NAME}" \
              --location="${REGION}" \
              --node-locations="${ZONE}" \
              --machine-type=tpu7x-standard-4t \
              --num-nodes=2 \
              --placement-policy="${WORKLOAD_POLICY_NAME}" \
              --reservation-affinity=specific \
              --reservation="${RESERVATION_NAME}" \
              --project="${PROJECT_ID}" || { _err=1; break; }
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          break
          ;;
      esac
    fi
  done
  [ "${_err}" -eq 0 ]
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools]
[ $? -eq 0 ] || exit 1
fi
elif [ "${TPU_TYPE}" = "v6e" ]; then
if [ "${USE_FLEX_START:-false}" = "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_flex_start]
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
_aihc_require_env "qwen3-coder-v6e" && {
  _err=0
  for _pool in tpu-v6e-pool-0 tpu-v6e-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Node pool ${_pool} already exists; skipping creation."
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          gcloud container node-pools create "${_pool}" \
              --cluster="${CLUSTER_NAME}" \
              --location="${REGION}" \
              --node-locations="${ZONE}" \
              --machine-type=ct6e-standard-4t \
              --tpu-topology=2x4 \
              --project="${PROJECT_ID}" \
              --reservation-affinity=none \
              --enable-autoscaling \
              --num-nodes=0 \
              --min-nodes=0 \
              --max-nodes=2 \
              --flex-start || { _err=1; break; }
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          break
          ;;
      esac
    fi
  done
  [ "${_err}" -eq 0 ]
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_flex_start]
[ $? -eq 0 ] || exit 1
elif [ "${USE_SPOT:-false}" = "true" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_spot]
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
_aihc_require_env "qwen3-coder-v6e" && {
  _err=0
  for _pool in tpu-v6e-pool-0 tpu-v6e-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Node pool ${_pool} already exists; skipping creation."
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          gcloud container node-pools create "${_pool}" \
              --cluster="${CLUSTER_NAME}" \
              --location="${REGION}" \
              --node-locations="${ZONE}" \
              --machine-type=ct6e-standard-4t \
              --tpu-topology=2x4 \
              --num-nodes=2 \
              --project="${PROJECT_ID}" \
              --spot || { _err=1; break; }
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          break
          ;;
      esac
    fi
  done
  [ "${_err}" -eq 0 ]
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e_spot]
[ $? -eq 0 ] || exit 1
else
# [START hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e]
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
_aihc_require_env "qwen3-coder-v6e" && {
  _err=0
  for _pool in tpu-v6e-pool-0 tpu-v6e-pool-1; do
    if _desc_err="$(gcloud container node-pools describe "${_pool}" \
        --cluster="${CLUSTER_NAME}" \
        --location="${REGION}" \
        --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      echo "Node pool ${_pool} already exists; skipping creation."
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
          gcloud container node-pools create "${_pool}" \
              --cluster="${CLUSTER_NAME}" \
              --location="${REGION}" \
              --node-locations="${ZONE}" \
              --machine-type=ct6e-standard-4t \
              --tpu-topology=2x4 \
              --num-nodes=2 \
              --reservation-affinity=specific \
              --reservation="${RESERVATION_NAME}" \
              --project="${PROJECT_ID}" || { _err=1; break; }
          ;;
        *)
          printf 'Error checking node pool %s:\n%s\n' "${_pool}" "${_desc_err}" >&2
          _err=1
          break
          ;;
      esac
    fi
  done
  [ "${_err}" -eq 0 ]
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_nodepools_v6e]
[ $? -eq 0 ] || exit 1
fi
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}" >&2
  exit 1
fi

# [START hypercomputer_tpu_infer_qwen3_coder_get_creds]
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
_aihc_require_env "qwen3-coder-v7x" "qwen3-coder-v6e" && \
  gcloud container clusters get-credentials "${CLUSTER_NAME}" \
    --location="${REGION}" \
    --project="${PROJECT_ID}"
# [END hypercomputer_tpu_infer_qwen3_coder_get_creds]
[ $? -eq 0 ] || exit 1

# [START hypercomputer_tpu_infer_qwen3_coder_create_secret]
_aihc_require_hf_token() {
  case "${HF_TOKEN:-}" in
    ""|YOUR_*)
      printf 'Error: HF_TOKEN is empty or still uses an unreplaced placeholder. Export HF_TOKEN and retry.\n' >&2
      return 1
      ;;
  esac
}
_aihc_require_hf_token && {
  kubectl create secret generic hf-secret \
      --from-literal=hf_api_token="${HF_TOKEN}" \
      --dry-run=client -o yaml | kubectl apply --server-side -f -
}
# [END hypercomputer_tpu_infer_qwen3_coder_create_secret]
[ $? -eq 0 ] || exit 1

# [START hypercomputer_tpu_infer_qwen3_coder_install_lws]
_aihc_wait_lws_webhook() {
  echo "Waiting for LWS controller to be ready..."
  kubectl wait --for=condition=Available --timeout=300s \
    deployment/lws-controller-manager -n lws-system || return 1
  if kubectl get deployment konnectivity-agent -n kube-system >/dev/null 2>&1; then
    kubectl wait --for=condition=Available --timeout=300s \
      deployment/konnectivity-agent -n kube-system || return 1
  fi
  kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s \
    validatingwebhookconfiguration/lws-validating-webhook-configuration || return 1
  kubectl wait --for=jsonpath='{.webhooks[0].clientConfig.caBundle}' --timeout=300s \
    mutatingwebhookconfiguration/lws-mutating-webhook-configuration || return 1

  echo "Waiting for all LWS controller replicas to serve the webhook on :9443..."
  local _attempt=1 _desired _pods _pod _total _serving
  while [ "${_attempt}" -le 60 ]; do
    _desired="$(kubectl get deployment lws-controller-manager -n lws-system \
      -o jsonpath='{.spec.replicas}' 2>/dev/null || echo 1)"
    _pods="$(kubectl get pods -n lws-system -l control-plane=controller-manager \
      --field-selector=status.phase=Running \
      -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)"
    _total=0
    _serving=0
    while IFS= read -r _pod; do
      [ -n "${_pod}" ] || continue
      _total=$((_total + 1))
      if kubectl logs -n lws-system "${_pod}" 2>/dev/null | grep -q "Serving webhook server"; then
        _serving=$((_serving + 1))
      fi
    done <<EOF
${_pods}
EOF
    if [ "${_total}" -gt 0 ] && [ "${_total}" -ge "${_desired:-1}" ] && [ "${_serving}" -eq "${_total}" ]; then
      echo "All ${_total} LWS controller replica(s) are serving the webhook on :9443."
      return 0
    fi
    echo "  ${_serving}/${_total} replica(s) serving (desired: ${_desired:-1}), attempt ${_attempt}/60..."
    _attempt=$((_attempt + 1))
    sleep 5
  done
  printf 'Error: timed out waiting for LWS webhook replicas to serve on :9443.\n' >&2
  return 1
}
kubectl apply --server-side -f https://github.com/kubernetes-sigs/lws/releases/download/v1.0.0/manifests.yaml && \
  _aihc_wait_lws_webhook
# [END hypercomputer_tpu_infer_qwen3_coder_install_lws]
[ $? -eq 0 ] || exit 1
