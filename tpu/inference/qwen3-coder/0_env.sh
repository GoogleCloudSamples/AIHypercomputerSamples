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

export TPU_TYPE="${TPU_TYPE:-v7x}"

if [ "${TPU_TYPE}" = "v6e" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_env_v6e]
export TPU_TYPE="v6e"
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 40 chars; start with a-z; only a-z, 0-9, -
export PROJECT_ID="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-central1
export ZONE="YOUR_ZONE" # for example, us-central1-b
export RESERVATION_NAME="YOUR_RESERVATION_NAME" # or "none" if using Spot or Flex-start VMs
export HF_TOKEN="YOUR_HF_TOKEN"
export SGLANG_IMAGE="lmsysorg/sglang:v0.1.0-tpu@sha256:290b7e1078e64bf5e8de9a83ba5cd02193258b9043fcefc2d6d4564b222805ae"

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
    case "${CLUSTER_NAME:-}${TPU_NAME:-}${GCS_BUCKET:-}${BUCKET_NAME:-}" in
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
    case "${_val}" in
      ""|YOUR_*)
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
  } > "${_tmp_file}" && mv -f "${_tmp_file}" "${env_file}" || {
    rm -f "${_tmp_file}"
    return 1
  }
  export AIHC_ENV_OK=1
  printf 'Environment validated and saved to %s (secrets excluded).\n' "${env_file}"
}

_aihc_init_env "qwen3-coder-v6e" 40 "CLUSTER_NAME" \
  TPU_TYPE CLUSTER_NAME PROJECT_ID REGION ZONE RESERVATION_NAME HF_TOKEN SGLANG_IMAGE
# [END hypercomputer_tpu_infer_qwen3_coder_env_v6e]

elif [ "${TPU_TYPE}" = "v7x" ]; then
# [START hypercomputer_tpu_infer_qwen3_coder_env]
export TPU_TYPE="v7x"
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 40 chars; start with a-z; only a-z, 0-9, -
export PROJECT_ID="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-central1
export ZONE="YOUR_ZONE" # for example, us-central1-c
export RESERVATION_NAME="YOUR_RESERVATION_NAME" # or "none" if using Spot or Flex-start VMs
export HF_TOKEN="YOUR_HF_TOKEN"
export SGLANG_IMAGE="lmsysorg/sglang:v0.1.0-tpu@sha256:290b7e1078e64bf5e8de9a83ba5cd02193258b9043fcefc2d6d4564b222805ae"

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
    case "${CLUSTER_NAME:-}${TPU_NAME:-}${GCS_BUCKET:-}${BUCKET_NAME:-}" in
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
    case "${_val}" in
      ""|YOUR_*)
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
  } > "${_tmp_file}" && mv -f "${_tmp_file}" "${env_file}" || {
    rm -f "${_tmp_file}"
    return 1
  }
  export AIHC_ENV_OK=1
  printf 'Environment validated and saved to %s (secrets excluded).\n' "${env_file}"
}

_aihc_init_env "qwen3-coder-v7x" 40 "CLUSTER_NAME" \
  TPU_TYPE CLUSTER_NAME PROJECT_ID REGION ZONE RESERVATION_NAME HF_TOKEN SGLANG_IMAGE && \
  export WORKLOAD_POLICY_NAME="${CLUSTER_NAME}-2x2x2-policy"
# [END hypercomputer_tpu_infer_qwen3_coder_env]

else
  printf "Error: Unsupported TPU_TYPE '%s'. Expected 'v6e' or 'v7x'.\n" "${TPU_TYPE}" >&2
  return 1 2>/dev/null || exit 1
fi
