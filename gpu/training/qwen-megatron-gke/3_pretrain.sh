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

echo "Submitting Qwen3-30B-A3B Megatron-Bridge pre-training JobSet (50 iterations)..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_pretrain_submit]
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

_aihc_wait_jobset_ready() {
  local _js="$1" _limit=120 _count=0 _ready="" _succeeded="" _bad_reason=""
  while true; do
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" = "True" ]; then
      printf 'Error: jobset/%s failed while starting. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${_js}" -o wide >&2 || true
      return 1
    fi
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Completed")].status}' 2>/dev/null || true)" = "True" ]; then
      return 0
    fi
    _bad_reason="$(kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${_js}" \
      -o jsonpath='{range .items[*].status.containerStatuses[*]}{.state.waiting.reason}{"\n"}{end}' 2>/dev/null \
      | grep -E '^(ImagePullBackOff|ErrImagePull|CrashLoopBackOff|CreateContainerConfigError|InvalidImageName)$' \
      | sed -n '1p' || true)"
    if [ -n "${_bad_reason}" ]; then
      printf 'Error: pod in jobset/%s entered %s. See the Troubleshooting section.\n' "${_js}" "${_bad_reason}" >&2
      kubectl describe pod -l "jobset.sigs.k8s.io/jobset-name=${_js}" >&2 || true
      return 1
    fi
    _ready="$(kubectl get job "${_js}-w-0" -o jsonpath='{.status.ready}' 2>/dev/null || true)"
    _succeeded="$(kubectl get job "${_js}-w-0" -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"
    if [ "${_ready}" = "2" ] || [ "${_succeeded}" = "2" ]; then
      return 0
    fi
    if [ "${_count}" -ge "${_limit}" ]; then
      printf 'Error: timed out waiting for jobset/%s Pods to become Ready. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      kubectl get workloads,pods -l "jobset.sigs.k8s.io/jobset-name=${_js}" -o wide >&2 || true
      return 1
    fi
    sleep 10
    _count=$((_count + 1))
  done
}

_aihc_submit_pretrain() {
  _aihc_require_env "qwen-megatron-gke" || return 1
  if [ -z "${TRAINING_PVC:-}" ]; then
    export TRAINING_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].metadata.name}')"
  fi
  if [ -z "${CHECKPOINT_PVC:-}" ]; then
    export CHECKPOINT_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].metadata.name}')"
  fi
  if [ -z "${TRAINING_PVC:-}" ] || [ -z "${CHECKPOINT_PVC:-}" ]; then
    printf 'Error: TRAINING_PVC or CHECKPOINT_PVC is empty. Run the PVC discovery step first.\n' >&2
    return 1
  fi
  # Remove any leftover immutable JobSet from a previous run and use a fresh RUN_NAME
  # so a fresh 50-iteration run never restores an older checkpoint and exits after 0 steps.
  kubectl delete jobset qwen3-30b-a3b --ignore-not-found || return 1
  kubectl wait --for=delete pod -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b --timeout=300s || true
  export RUN_NAME="qwen3-30b-a3b-$(date -u +%Y%m%d-%H%M%S)"
  export TRAIN_ITERS=50
  _aihc_persist_vars "qwen-megatron-gke" TRAINING_PVC CHECKPOINT_PVC RUN_NAME
  printf 'Using RUN_NAME=%s (checkpoints saved to /checkpoint-data/%s)\n' "${RUN_NAME}" "${RUN_NAME}"
  envsubst '${TRAINING_PVC} ${CHECKPOINT_PVC} ${TRAIN_ITERS} ${RUN_NAME}' < qwen3-30b-a3b-pretrain-jobset.yaml | kubectl apply -f - || return 1
  _aihc_wait_jobset_ready "qwen3-30b-a3b" || return 1
  kubectl get workloads,jobset,pods -o wide
}

_aihc_submit_pretrain
# [END hypercomputer_gpu_train_qwen_megatron_gke_pretrain_submit]
submit_rc=$?
[ "${submit_rc}" -eq 0 ] || exit "${submit_rc}"

echo "Waiting for pre-training JobSet to complete (~20-25 minutes including final async checkpoint flush)..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_pretrain_monitor]
_aihc_wait_jobset_complete() {
  local _js="$1" _limit=240 _count=0
  while true; do
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Completed")].status}' 2>/dev/null || true)" = "True" ]; then
      return 0
    fi
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" = "True" ]; then
      printf 'Error: jobset/%s failed. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      kubectl logs --tail=100 -l "jobset.sigs.k8s.io/jobset-name=${_js},batch.kubernetes.io/job-completion-index=0" -c megatron-bridge >&2 || true
      kubectl logs --tail=100 -l "jobset.sigs.k8s.io/jobset-name=${_js},batch.kubernetes.io/job-completion-index=1" -c megatron-bridge >&2 || true
      return 1
    fi
    if [ "${_count}" -ge "${_limit}" ]; then
      printf 'Error: timed out waiting for jobset/%s to complete. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${_js}" -o wide >&2 || true
      return 1
    fi
    sleep 10
    _count=$((_count + 1))
  done
}

_aihc_wait_jobset_complete "qwen3-30b-a3b" && {
  kubectl logs --tail=-1 \
    -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=0 \
    -c megatron-bridge | grep -E "Sourcing /|scheduled an async|successfully saved" | tail -n 25
  kubectl logs --tail=-1 \
    -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=1 \
    -c megatron-bridge | grep -E "async checkpoint|iteration +(1|2|24|25|26|27|49|50)/|save-checkpoint" | tail -n 35
}
# [END hypercomputer_gpu_train_qwen_megatron_gke_pretrain_monitor]
mon_rc=$?
[ "${mon_rc}" -eq 0 ] || exit "${mon_rc}"

# Save Run 1 logs locally before 4_resume_training.sh deletes the completed JobSet
# so *_validation.sh can verify Run 1 loss convergence and iter 25 async overlap.
echo "Capturing Run 1 logs for validation..."
kubectl logs --tail=-1 \
  -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=0 \
  -c megatron-bridge > pretrain_run1_node0.log
kubectl logs --tail=-1 \
  -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=1 \
  -c megatron-bridge > pretrain_run1_node1.log

echo "Inspecting Cloud Storage dataset and checkpoints..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_verify_checkpoints]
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

_aihc_verify_checkpoints() {
  _aihc_require_env "qwen-megatron-gke" || return 1
  export TRAINING_BUCKET="$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].spec.csi.volumeHandle}')"
  export CHECKPOINT_BUCKET="$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].spec.csi.volumeHandle}')"
  if [ -z "${TRAINING_BUCKET}" ] || [ -z "${CHECKPOINT_BUCKET}" ] || [ -z "${RUN_NAME:-}" ]; then
    printf 'Error: TRAINING_BUCKET, CHECKPOINT_BUCKET, or RUN_NAME is empty.\n' >&2
    return 1
  fi
  _aihc_persist_vars "qwen-megatron-gke" TRAINING_BUCKET CHECKPOINT_BUCKET
  gcloud storage ls "gs://${TRAINING_BUCKET}/dataset/" || return 1
  gcloud storage ls "gs://${CHECKPOINT_BUCKET}/${RUN_NAME}/" || return 1
  gcloud storage ls "gs://${CHECKPOINT_BUCKET}/${RUN_NAME}/iter_0000025/" | sed -n '1,25p' || return 1
  gcloud storage ls "gs://${CHECKPOINT_BUCKET}/${RUN_NAME}/iter_0000050/" | sed -n '1,25p' || return 1
}

_aihc_verify_checkpoints
# [END hypercomputer_gpu_train_qwen_megatron_gke_verify_checkpoints]
verify_rc=$?
[ "${verify_rc}" -eq 0 ] || exit "${verify_rc}"

echo "Initial 50-iteration pre-training completed."
