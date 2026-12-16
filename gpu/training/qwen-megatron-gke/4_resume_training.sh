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

echo "Relaunching Qwen3-30B-A3B JobSet to resume from iter_0000050 through iteration 55 (~20-25 minutes)..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_resume_training]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}

_aihc_wait_jobset_ready() {
  local _js="$1" _limit=120 _count=0 _ready="" _succeeded="" _bad_reason=""
  while true; do
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" = "True" ]; then
      printf 'Error: resumed jobset/%s failed while starting. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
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
      printf 'Error: pod in resumed jobset/%s entered %s. See the Troubleshooting section.\n' "${_js}" "${_bad_reason}" >&2
      kubectl describe pod -l "jobset.sigs.k8s.io/jobset-name=${_js}" >&2 || true
      return 1
    fi
    _ready="$(kubectl get job "${_js}-w-0" -o jsonpath='{.status.ready}' 2>/dev/null || true)"
    _succeeded="$(kubectl get job "${_js}-w-0" -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"
    if [ "${_ready}" = "2" ] || [ "${_succeeded}" = "2" ]; then
      return 0
    fi
    if [ "${_count}" -ge "${_limit}" ]; then
      printf 'Error: timed out waiting for resumed jobset/%s Pods to become Ready. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      return 1
    fi
    sleep 10
    _count=$((_count + 1))
  done
}

_aihc_wait_jobset_complete() {
  local _js="$1" _limit=240 _count=0
  while true; do
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Completed")].status}' 2>/dev/null || true)" = "True" ]; then
      return 0
    fi
    if [ "$(kubectl get jobset "${_js}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" = "True" ]; then
      printf 'Error: resumed jobset/%s failed. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      kubectl logs --tail=100 -l "jobset.sigs.k8s.io/jobset-name=${_js},batch.kubernetes.io/job-completion-index=0" -c megatron-bridge >&2 || true
      kubectl logs --tail=100 -l "jobset.sigs.k8s.io/jobset-name=${_js},batch.kubernetes.io/job-completion-index=1" -c megatron-bridge >&2 || true
      return 1
    fi
    if [ "${_count}" -ge "${_limit}" ]; then
      printf 'Error: timed out waiting for resumed jobset/%s to complete. See the Troubleshooting section.\n' "${_js}" >&2
      kubectl describe jobset "${_js}" >&2 || true
      kubectl get pods -l "jobset.sigs.k8s.io/jobset-name=${_js}" -o wide >&2 || true
      return 1
    fi
    sleep 10
    _count=$((_count + 1))
  done
}

_aihc_resume_pretrain() {
  _aihc_require_env "qwen-megatron-gke" || return 1
  if [ -z "${TRAINING_PVC:-}" ]; then
    export TRAINING_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].metadata.name}')"
  fi
  if [ -z "${CHECKPOINT_PVC:-}" ]; then
    export CHECKPOINT_PVC="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].metadata.name}')"
  fi
  if [ -z "${TRAINING_PVC:-}" ] || [ -z "${CHECKPOINT_PVC:-}" ] || [ -z "${RUN_NAME:-}" ]; then
    printf 'Error: TRAINING_PVC, CHECKPOINT_PVC, or RUN_NAME is empty. Run Step 3 (Run the multi-host pre-training workload) first or export RUN_NAME.\n' >&2
    return 1
  fi
  kubectl delete jobset qwen3-30b-a3b --ignore-not-found || return 1
  kubectl wait --for=delete pod -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b --timeout=300s || true
  export TRAIN_ITERS=55
  printf 'Resuming RUN_NAME=%s through iteration %s...\n' "${RUN_NAME}" "${TRAIN_ITERS}"
  envsubst '${TRAINING_PVC} ${CHECKPOINT_PVC} ${TRAIN_ITERS} ${RUN_NAME}' < qwen3-30b-a3b-pretrain-jobset.yaml | kubectl apply -f - || return 1
  _aihc_wait_jobset_ready "qwen3-30b-a3b" || return 1
  _aihc_wait_jobset_complete "qwen3-30b-a3b" || return 1
  kubectl logs --tail=-1 \
    -l jobset.sigs.k8s.io/jobset-name=qwen3-30b-a3b,batch.kubernetes.io/job-completion-index=1 \
    -c megatron-bridge | grep -E "iteration +(51|52|53|54|55)/" | tail -n 20
}

_aihc_resume_pretrain
# [END hypercomputer_gpu_train_qwen_megatron_gke_resume_training]
resume_rc=$?
[ "${resume_rc}" -eq 0 ] || exit "${resume_rc}"

echo "Checkpoint resumption through iteration 55 completed."
