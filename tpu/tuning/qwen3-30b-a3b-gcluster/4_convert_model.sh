#!/bin/bash
#
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
_aihc_require_env "pt-cuj-003-qwen"

# Ensure JobSet and Kueue controllers are ready before workload submission
kubectl wait --for=condition=Available --timeout=300s deployment/jobset-controller-manager -n jobset-system
kubectl wait --for=condition=Available --timeout=300s deployment/kueue-controller-manager -n kueue-system

echo "[$(date)] ==================== Submitting Model Conversion Workload... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_model]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "pt-cuj-003-qwen"; then
  if ! kubectl get secret hf-secret >/dev/null 2>&1 || [ ! -f "./gke-templates/jobset.tmpl" ]; then
    printf 'Error: hf-secret or ./gke-templates/jobset.tmpl is missing. Run Step 1 of "Convert the model to MaxText format" first.\n' >&2
    false
  elif ! _jobsets_json="$(kubectl get jobsets.jobset.x-k8s.io -o json)"; then
    printf 'Error: unable to query active JobSets. Verify cluster credentials first.\n' >&2
    false
  else
    _active_jobs="$(printf '%s' "${_jobsets_json}" | python3 -c '
import json, sys
data = json.load(sys.stdin)
terminal = {"Completed", "JobSetCompleted", "Succeeded", "Failed", "JobSetFailed"}
active = []
for item in data.get("items", []):
    if item.get("metadata", {}).get("deletionTimestamp"):
        continue
    conds = item.get("status", {}).get("conditions") or []
    if not any(c.get("status") == "True" and c.get("type") in terminal for c in conds):
        active.append(item.get("metadata", {}).get("name", "<unknown>"))
print(" ".join(active))
')"
    if [ -n "${_active_jobs}" ]; then
      printf 'Error: active workload(s) still holding the TPU slice: %s\n' "${_active_jobs}" >&2
      printf 'Wait for completion or cancel with ./gcluster job cancel <JOB_NAME> before starting conversion.\n' >&2
      ./gcluster job list
      false
    else
      export H2M_JOB_NAME="qw-h2m-$(date +%m%d%H%M%S)"
      (
        umask 077
        mkdir -p "${HOME}/.config/aihypercomputer"
        _state_file="${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
        _tmp="$(mktemp "${HOME}/.config/aihypercomputer/.qwen3-30b-rl.run_state.XXXXXX")" || exit 1
        if [ -f "${_state_file}" ]; then
          grep -v -E '^export H2M_JOB_NAME=' "${_state_file}" > "${_tmp}" 2>/dev/null || true
        fi
        printf 'export H2M_JOB_NAME=%q\n' "${H2M_JOB_NAME}" >> "${_tmp}"
        mv -f "${_tmp}" "${_state_file}"
      )

      ./gcluster job submit \
        --name "${H2M_JOB_NAME}" \
        --num-slices 1 \
        --image "${CLOUD_IMAGE_NAME:?}" \
        --compute-type "${COMPUTE_TYPE:?}" \
        --topology "${TOPOLOGY:?}" \
        --gke-custom-templates-path "./gke-templates" \
        --await-job-completion \
        --timeout "2h" \
        --command "[ \"\$JOB_COMPLETION_INDEX\" != \"0\" ] || \
        python3 -m maxtext.checkpoint_conversion.to_maxtext \
        model_name=${MODEL_NAME:?} \
        --hf_model_path='Qwen/Qwen3-30B-A3B-Instruct-2507' \
        base_output_directory=gs://${GCS_BUCKET:?}/${MODEL_NAME}/max-text-format/ \
        scan_layers=True \
        use_multimodal=False \
        skip_jax_distributed_system=true \
        checkpoint_storage_use_zarr3=0 \
        checkpoint_storage_use_ocdbt=0 \
        hardware=cpu \
        --lazy_load_tensors=True"
    fi
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_model]
echo "[$(date)] ==================== Model converted successfully. ===================="
