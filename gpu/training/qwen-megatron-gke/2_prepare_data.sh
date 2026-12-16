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

echo "Discovering Cloud Storage FUSE PersistentVolumeClaims..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_get_pvcs]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
type _aihc_persist_vars >/dev/null 2>&1 || _aihc_persist_vars() {
  local _slug="$1"; shift
  local _dir="${HOME}/.config/aihypercomputer" _file="${HOME}/.config/aihypercomputer/${_slug}.env" _created=0
  if [ ! -f "${_file}" ]; then (umask 077 && mkdir -p "${_dir}") || return 1; _created=1; fi
  local _tmp _pat="" _v _val
  _tmp="$(umask 077 && mktemp "${_dir}/.${_slug}.env.XXXXXX")" || return 1
  for _v in "$@"; do _pat="${_pat:+${_pat}|}${_v}"; done
  {
    if [ "${_created}" -eq 0 ]; then
      if [ -n "${_pat}" ]; then grep -Ev "^export (${_pat})=" "${_file}" || true; else cat "${_file}"; fi
    else
      printf 'export AIHC_ENV_OK=1\n'
    fi
    for _v in "$@"; do
      case "${_v}" in HF_TOKEN|HUGGING_FACE_TOKEN|WANDB_API_KEY) continue ;; esac
      _val="$(printenv "${_v}" 2>/dev/null || true)"
      if [ -n "${_val}" ]; then printf 'export %s=%q\n' "${_v}" "${_val}"; fi
    done
  } > "${_tmp}" && mv -f "${_tmp}" "${_file}" || { rm -f "${_tmp}"; return 1; }
}

_aihc_discover_pvcs() {
  export TRAINING_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].metadata.name}')"
  export CHECKPOINT_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].metadata.name}')"
  export TRAINING_BUCKET="$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].spec.csi.volumeHandle}' 2>/dev/null || true)"
  export CHECKPOINT_BUCKET="$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].spec.csi.volumeHandle}' 2>/dev/null || true)"
  if [ -z "${TRAINING_PVC}" ] || [ -z "${CHECKPOINT_PVC}" ]; then
    printf 'Error: could not find gcsfusecsi-training or gcsfusecsi-checkpointing PVC in the cluster. See the Troubleshooting section.\n' >&2
    kubectl get pvc >&2 || true
    return 1
  fi
  _aihc_persist_vars "qwen-megatron-gke" TRAINING_PVC CHECKPOINT_PVC TRAINING_BUCKET CHECKPOINT_BUCKET
  printf 'Training PVC:   %s\n' "${TRAINING_PVC}"
  printf 'Checkpoint PVC: %s\n' "${CHECKPOINT_PVC}"
}

_aihc_require_env "qwen-megatron-gke" && _aihc_discover_pvcs
# [END hypercomputer_gpu_train_qwen_megatron_gke_get_pvcs]
pvc_rc=$?
[ "${pvc_rc}" -eq 0 ] || exit "${pvc_rc}"

echo "Submitting the tokenized C4 dataset preparation Job..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_data_prep_run]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}

_aihc_wait_job() {
  local _job="$1" _limit=120 _count=0 _conds="" _bad_reason=""
  while true; do
    _conds="$(kubectl get job "${_job}" -o jsonpath='{.status.conditions[?(@.status=="True")].type}' 2>/dev/null || true)"
    case " ${_conds} " in
      *" Complete "*) return 0 ;;
      *" Failed "*)
        printf 'Error: job/%s failed. See the Troubleshooting section.\n' "${_job}" >&2
        kubectl describe job "${_job}" >&2 || true
        kubectl logs --tail=100 "job/${_job}" -c data-prep >&2 || true
        return 1
        ;;
    esac
    _bad_reason="$(kubectl get pods -l "job-name=${_job}" \
      -o jsonpath='{range .items[*].status.containerStatuses[*]}{.state.waiting.reason}{"\n"}{end}' 2>/dev/null \
      | grep -E '^(ImagePullBackOff|ErrImagePull|CrashLoopBackOff|CreateContainerConfigError|InvalidImageName)$' \
      | sed -n '1p' || true)"
    if [ -n "${_bad_reason}" ]; then
      printf 'Error: pod for job/%s entered %s. See the Troubleshooting section.\n' "${_job}" "${_bad_reason}" >&2
      kubectl describe pod -l "job-name=${_job}" >&2 || true
      return 1
    fi
    if [ "${_count}" -ge "${_limit}" ]; then
      printf 'Error: timed out waiting for job/%s to complete. See the Troubleshooting section.\n' "${_job}" >&2
      kubectl describe job "${_job}" >&2 || true
      kubectl describe pod -l "job-name=${_job}" >&2 || true
      return 1
    fi
    sleep 10
    _count=$((_count + 1))
  done
}

_aihc_run_data_prep() {
  _aihc_require_env "qwen-megatron-gke" || return 1
  if [ -z "${TRAINING_PVC:-}" ]; then
    export TRAINING_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].metadata.name}')"
  fi
  if [ -z "${TRAINING_PVC:-}" ]; then
    printf 'Error: TRAINING_PVC is empty. Run the PVC discovery step first.\n' >&2
    return 1
  fi
  # Jobs are immutable, so remove any leftover job from a previous run.
  kubectl delete job qwen3-data-prep --ignore-not-found || return 1
  envsubst '${TRAINING_PVC}' < qwen3-data-prep.yaml | kubectl apply -f - || return 1
  _aihc_wait_job "qwen3-data-prep" || return 1
  kubectl logs --tail=-1 job/qwen3-data-prep -c data-prep
}

_aihc_run_data_prep
# [END hypercomputer_gpu_train_qwen_megatron_gke_data_prep_run]
prep_rc=$?
[ "${prep_rc}" -eq 0 ] || exit "${prep_rc}"

echo "Dataset preparation job completed."
