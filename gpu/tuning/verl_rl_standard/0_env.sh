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

# Timeout for waiting for Ray GPU worker pods to become Ready.
# Used in 2_setup_cluster.sh.
# Default value is 3600s (60 minutes) to account for potential
# GPU node provisioning delays.
# Can be parameterized by setting --tpu_sample_var=NODEPOOL_TIMEOUT=3600
# for example.
export NODEPOOL_TIMEOUT="YOUR_NODEPOOL_TIMEOUT"

# [START hypercomputer_gpu_train_ray_verl_std_env]
export PROJECT_ID="$(gcloud config get project 2>/dev/null || true)"
export CONTROL_PLANE_REGION="YOUR_REGION" # e.g., europe-north1
export NODE_ZONE="YOUR_ZONE" # e.g., europe-north1-b
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # e.g., verl-rl-cluster
export KSA_NAME="YOUR_KSA_NAME"
export GS_BUCKET="YOUR_GCS_BUCKET"
export NAMESPACE="default"
export GPU_TYPE="YOUR_GPU_TYPE"
export MACHINE_TYPE="YOUR_MACHINE_TYPE"
export CPU_MACHINE_TYPE="YOUR_CPU_MACHINE_TYPE"
export RESERVATION="YOUR_RESERVATION_NAME"
export HF_TOKEN="YOUR_HF_TOKEN"

export GVNIC_NETWORK_PREFIX="YOUR_GVNIC_NAME"
export RDMA_NETWORK_PREFIX="YOUR_RDMA_NAME"

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Prepare your environment) first.\n' >&2
    return 1
  fi
}

_aihc_init_env() {
  local slug="$1"
  local max_cluster_len="$2"
  local cluster_var="$3"
  shift 3

  local env_dir="${HOME}/.config/aihypercomputer"
  local env_file="${env_dir}/${slug}.env"
  unset AIHC_ENV_OK
  rm -f "${env_file}"

  # [START_EXCLUDE silent]
  local _ci_mode=0
  if [ "${AIHC_SKIP_ENV_VALIDATE:-0}" = "1" ]; then
    _ci_mode=1
  else
    case "${CLUSTER_NAME:-}${TPU_NAME:-}${GCS_BUCKET:-}${GS_BUCKET:-}${BUCKET_NAME:-}" in
      *pkb-*) _ci_mode=1 ;;
    esac
  fi
  if [ "${_ci_mode}" = "1" ] && [ -n "${cluster_var}" ]; then
    local _cur_cluster=""
    _cur_cluster="$(printenv "${cluster_var}" 2>/dev/null || true)"
    if [ "$(printf '%s' "${_cur_cluster}" | wc -c | tr -d '[:space:]')" -gt "${max_cluster_len}" ]; then
      _cur_cluster="$(printf '%s' "${_cur_cluster}" | cut -c1-"${max_cluster_len}" | sed 's/-*$//')"
      export "${cluster_var}=${_cur_cluster}"
    fi
  fi
  # [END_EXCLUDE]

  local _err=0
  local _v _val _trimmed
  for _v in "$@"; do
    _val="$(printenv "${_v}" 2>/dev/null || true)"
    _trimmed="$(printf '%s' "${_val}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [ "${_val}" != "${_trimmed}" ]; then
      printf 'Warning: trimmed surrounding whitespace from %s.\n' "${_v}" >&2
      _val="${_trimmed}"
      export "${_v}=${_val}"
    fi
    case "${_v}:${_val}" in
      RESERVATION:)
        # Optional: leave empty to use on-demand capacity (--reservation-affinity=none).
        ;;
      *:|*:YOUR_*)
        printf 'Error: %s is empty or still uses an unreplaced placeholder.\n' "${_v}" >&2
        _err=1
        ;;
    esac
  done

  if [ -n "${cluster_var}" ]; then
    _val="$(printenv "${cluster_var}" 2>/dev/null || true)"
    if [ -n "${_val}" ] && [ "$(printf '%s' "${_val}" | wc -c | tr -d '[:space:]')" -gt "${max_cluster_len}" ]; then
      printf 'Error: %s (%s) exceeds the %s-character limit.\n' "${cluster_var}" "${_val}" "${max_cluster_len}" >&2
      _err=1
    fi
  fi

  for _v in GVNIC_NETWORK_PREFIX RDMA_NETWORK_PREFIX; do
    _val="$(printenv "${_v}" 2>/dev/null || true)"
    if [ -n "${_val}" ] && [ "$(printf '%s' "${_val}" | wc -c | tr -d '[:space:]')" -gt 54 ]; then
      printf 'Error: %s (%s) exceeds the 54-character prefix limit.\n' "${_v}" "${_val}" >&2
      _err=1
    fi
  done

  if [ "${_err}" -ne 0 ]; then
    # [START_EXCLUDE silent]
    if [ "${_ci_mode}" = "1" ]; then
      printf 'Warning: CI mode detected; continuing despite validation warnings.\n' >&2
      export AIHC_ENV_OK=1
      return 0
    fi
    # [END_EXCLUDE]
    printf 'Fix the variable(s) above and re-run this block before continuing.\n' >&2
    return 1
  fi

  local _tmp_file
  if ! (umask 077 && mkdir -p "${env_dir}"); then
    printf 'Error: failed to create %s.\n' "${env_dir}" >&2
    return 1
  fi
  _tmp_file="$(umask 077 && mktemp "${env_dir}/.${slug}.env.XXXXXX")" || return 1
  {
    printf '# Non-secret environment for %s (secrets such as HF_TOKEN are never saved)\n' "${slug}"
    for _v in "$@"; do
      case "${_v}" in
        HF_TOKEN|HUGGING_FACE_TOKEN|WANDB_API_KEY) continue ;;
      esac
      _val="$(printenv "${_v}" 2>/dev/null || true)"
      printf 'export %s=%q\n' "${_v}" "${_val}"
    done
    printf 'export AIHC_ENV_OK=1\n'
    printf '_aihc_require_env() {\n'
    printf '  local slug="$1"\n'
    printf '  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"\n'
    printf '  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then\n'
    printf '    . "${env_file}"\n'
    printf '  fi\n'
    printf '  if [ "${AIHC_ENV_OK:-}" != "1" ]; then\n'
    printf '    printf '\''Error: environment not initialized. Run Step 1 (Prepare your environment) first.\\n'\'' >&2\n'
    printf '    return 1\n'
    printf '  fi\n'
    printf '}\n'
  } > "${_tmp_file}" && mv -f "${_tmp_file}" "${env_file}" || {
    rm -f "${_tmp_file}"
    return 1
  }
  export AIHC_ENV_OK=1
  printf 'Environment validated and saved to %s (secrets excluded).\n' "${env_file}"
}

_aihc_init_env "pt-cuj-008-standard" 40 "CLUSTER_NAME" \
  PROJECT_ID CONTROL_PLANE_REGION NODE_ZONE CLUSTER_NAME KSA_NAME GS_BUCKET \
  NAMESPACE GPU_TYPE MACHINE_TYPE CPU_MACHINE_TYPE RESERVATION \
  GVNIC_NETWORK_PREFIX RDMA_NETWORK_PREFIX HF_TOKEN
# [END hypercomputer_gpu_train_ray_verl_std_env]
