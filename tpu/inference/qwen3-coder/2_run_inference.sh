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
# [START hypercomputer_tpu_infer_qwen3_coder_apply_manifest]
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
  envsubst '$SGLANG_IMAGE' < qwen3-coder-480b-multihost-disagg-v7x.yaml | kubectl apply -f -
}
# [END hypercomputer_tpu_infer_qwen3_coder_apply_manifest]
[ $? -eq 0 ] || exit 1
elif [ "${TPU_TYPE}" = "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_apply_manifest_v6e]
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
  envsubst '$SGLANG_IMAGE' < qwen3-coder-30b-multihost-disagg-v6e-2x4.yaml | kubectl apply -f -
}
# [END hypercomputer_tpu_infer_qwen3_coder_apply_manifest_v6e]
[ $? -eq 0 ] || exit 1
else
  echo "Unsupported TPU_TYPE: ${TPU_TYPE}" >&2
  exit 1
fi

_aihc_wait_sglang_ready() {
  local _interval=30 _max_polls=180 _poll=1
  local _prefill _decode _router _bad_pods
  while [ "${_poll}" -le "${_max_polls}" ]; do
    _bad_pods="$(kubectl get pods -l 'app in (sglang-prefill,sglang-decode,sglang-router)' \
      -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.phase}{" "}{range .status.containerStatuses[*]}{.state.waiting.reason}{" "}{.lastState.terminated.reason}{" "}{end}{"\n"}{end}' 2>/dev/null \
      | grep -wE 'Failed|CrashLoopBackOff|ImagePullBackOff|ErrImagePull|CreateContainerConfigError|InvalidImageName|OOMKilled' || true)"
    if [ -n "${_bad_pods}" ]; then
      printf 'Error: one or more SGLang Pods entered a failure state:\n%s\n' "${_bad_pods}" >&2
      printf 'Inspect with: kubectl describe pods -l "app in (sglang-prefill,sglang-decode,sglang-router)"\n' >&2
      return 1
    fi
    _prefill="$(kubectl get lws sglang-tpu-prefill -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    _decode="$(kubectl get lws sglang-tpu-decode -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    _router="$(kubectl get deployment sglang-router -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || true)"
    if [ "${_prefill}" = "True" ] && [ "${_decode}" = "True" ] && [ "${_router}" = "True" ]; then
      echo "All SGLang workloads (prefill, decode, router) are Available."
      return 0
    fi
    printf '[%d/%d] Waiting for SGLang (prefill=%s, decode=%s, router=%s)...\n' \
      "${_poll}" "${_max_polls}" "${_prefill:-Pending}" "${_decode:-Pending}" "${_router:-Pending}"
    _poll=$((_poll + 1))
    sleep "${_interval}"
  done
  printf 'Error: timed out after %ds waiting for SGLang workloads to become Available.\n' "$((_interval * _max_polls))" >&2
  kubectl get pods -l 'app in (sglang-prefill,sglang-decode,sglang-router)' >&2 || true
  return 1
}
_aihc_wait_sglang_ready
