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

# [START hypercomputer_tpu_tune_qwen3_30b_rl_env_v2]
export PROJECT="YOUR_PROJECT_ID" # e.g., my-gcp-project
export REGION="YOUR_REGION" # e.g., us-central1
export ZONE="YOUR_ZONE" # e.g., us-central1-b
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # e.g., qwen3-rl
export GCS_BUCKET="YOUR_BUCKET_NAME" # e.g., my-qwen3-rl-bucket
export CLOUD_IMAGE_NAME="us-docker.pkg.dev/cloud-tpu-images/maxtext-images/tpu_post_training:0.2.4"
export COMPUTE_TYPE="ct6e-standard-4t"
export TOPOLOGY="4x8"
export CLUSTER_NODEPOOL_COUNT=1
export RESERVATION="YOUR_RESERVATION_NAME"
export MODEL_NAME="qwen3-30b-a3b"
export NUM_BATCHES=50
export CLUSTER_TOOLKIT_VERSION="v1.103.0"
export HF_TOKEN="YOUR_HF_TOKEN"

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
    case "${CLUSTER_NAME:-}${GCS_BUCKET:-}" in
      *pkb-*) _ci_mode=1 ;;
    esac
  fi
  if [ "${_ci_mode}" = "1" ] && [ -n "${cluster_var}" ]; then
    local _cur_cluster=""
    _cur_cluster="$(printenv "${cluster_var}" 2>/dev/null || true)"
    case "${_cur_cluster}" in
      pkb-*-cluster)
        _cur_cluster="${_cur_cluster%-cluster}"
        export "${cluster_var}=${_cur_cluster}"
        ;;
    esac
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
    case "${_v}" in
      HF_TOKEN|HUGGING_FACE_TOKEN|WANDB_API_KEY)
        case "${_val}" in
          *[[:space:]]*)
            printf 'Error: %s must not contain whitespace.\n' "${_v}" >&2
            _err=1
            ;;
        esac
        ;;
    esac
  done

  if [ -n "${cluster_var}" ]; then
    _val="$(printenv "${cluster_var}" 2>/dev/null || true)"
    if [ -n "${_val}" ]; then
      if [ "$(printf '%s' "${_val}" | wc -c | tr -d '[:space:]')" -gt "${max_cluster_len}" ]; then
        printf 'Error: %s (%s) exceeds the %s-character limit.\n' "${cluster_var}" "${_val}" "${max_cluster_len}" >&2
        _err=1
      elif ! printf '%s' "${_val}" | grep -Eq '^[a-z]([a-z0-9-]{0,18}[a-z0-9])?$'; then
        printf 'Error: %s (%s) must start with a lowercase letter, end with a lowercase letter or number, and use only lowercase letters, numbers, and hyphens.\n' "${cluster_var}" "${_val}" >&2
        _err=1
      fi
    fi
  fi

  if [ -n "${REGION:-}" ] && [ -n "${ZONE:-}" ]; then
    case "${ZONE}" in
      "${REGION}"-*) ;;
      *)
        printf 'Error: ZONE (%s) must be inside REGION (%s).\n' "${ZONE}" "${REGION}" >&2
        _err=1
        ;;
    esac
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

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2
    return 1
  fi
}

_aihc_init_env "pt-cuj-003-qwen" 20 "CLUSTER_NAME" \
  PROJECT REGION ZONE CLUSTER_NAME GCS_BUCKET CLOUD_IMAGE_NAME \
  COMPUTE_TYPE TOPOLOGY CLUSTER_NODEPOOL_COUNT RESERVATION \
  MODEL_NAME NUM_BATCHES CLUSTER_TOOLKIT_VERSION HF_TOKEN
# [END hypercomputer_tpu_tune_qwen3_30b_rl_env_v2]
