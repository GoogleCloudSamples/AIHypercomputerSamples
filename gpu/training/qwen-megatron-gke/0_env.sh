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

# [START hypercomputer_gpu_train_qwen_megatron_gke_env]
export PROJECT_ID="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-central1
export ZONE="YOUR_ZONE" # for example, us-central1-b
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 20 chars; start with a-z; only a-z, 0-9, -
export BUCKET_NAME="YOUR_GCS_BUCKET" # globally unique Cloud Storage bucket for Terraform state
export RESERVATION_NAME="YOUR_RESERVATION_NAME" # reservation name or RESERVATION_NAME/reservationBlocks/RESERVATION_BLOCK_NAME
export CLUSTER_TOOLKIT_VERSION="v1.109.0"
export NODE_COUNT=2
# Restrict GKE control plane access to your workstation's public IPv4 (/32).
# Export AUTHORIZED_CIDR before running (for example, "203.0.113.10/32") to use a custom CIDR.
if [ -z "${AUTHORIZED_CIDR:-}" ]; then
  _my_ip="$(curl -4 -fsS --max-time 5 https://ifconfig.me 2>/dev/null | tr -d '[:space:]' || true)"
  case "${_my_ip}" in
    *.*.*.*) export AUTHORIZED_CIDR="${_my_ip}/32" ;;
    *) export AUTHORIZED_CIDR="" ;;
  esac
  unset _my_ip
fi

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
    case "${_cur_cluster}" in
      pkb-*-cluster) _cur_cluster="${_cur_cluster%-cluster}" ;;
    esac
    if [ "$(printf '%s' "${_cur_cluster}" | wc -c | tr -d '[:space:]')" -gt "${max_cluster_len}" ]; then
      _cur_cluster="$(printf '%s' "${_cur_cluster}" | cut -c1-"${max_cluster_len}" | sed 's/-*$//')"
    fi
    if [ -n "${_cur_cluster}" ]; then
      export "${cluster_var}=${_cur_cluster}"
    fi
  fi
  if [ "${_ci_mode}" = "1" ] && [ -z "${AUTHORIZED_CIDR:-}" ]; then
    export AUTHORIZED_CIDR="0.0.0.0/0"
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
        if [ "${_v}" = "AUTHORIZED_CIDR" ]; then
          printf '  Hint: export AUTHORIZED_CIDR="<workstation-ipv4>/32" if automatic IP lookup is unavailable.\n' >&2
        fi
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
    printf '# Non-secret environment for %s (secrets such as HF_TOKEN and WANDB_API_KEY are never saved)\n' "${slug}"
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
  if command -v gcloud >/dev/null 2>&1; then
    gcloud config set project "${PROJECT_ID}" >/dev/null 2>&1 || \
      printf 'Warning: could not set gcloud project to %s.\n' "${PROJECT_ID}" >&2
    gcloud config set billing/quota_project "${PROJECT_ID}" >/dev/null 2>&1 || \
      printf 'Warning: could not set gcloud billing/quota_project to %s.\n' "${PROJECT_ID}" >&2
    if [ -z "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] && \
       [ -f "${CLOUDSDK_CONFIG:-${HOME}/.config/gcloud}/application_default_credentials.json" ]; then
      gcloud auth application-default set-quota-project "${PROJECT_ID}" >/dev/null 2>&1 || \
        printf 'Warning: could not set ADC quota project. Run: gcloud auth application-default set-quota-project "%s"\n' "${PROJECT_ID}" >&2
    fi
  fi
  printf 'Environment validated and saved to %s (secrets excluded).\n' "${env_file}"
}

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2
    return 1
  fi
}

_aihc_persist_vars() {
  local slug="$1"
  shift
  local env_dir="${HOME}/.config/aihypercomputer"
  local env_file="${env_dir}/${slug}.env"
  local _created=0
  if [ ! -f "${env_file}" ]; then
    (umask 077 && mkdir -p "${env_dir}") || return 1
    _created=1
  fi
  local _tmp_file _pat _v _val
  _tmp_file="$(umask 077 && mktemp "${env_dir}/.${slug}.env.XXXXXX")" || return 1
  _pat=""
  for _v in "$@"; do
    _pat="${_pat:+${_pat}|}${_v}"
  done
  {
    if [ "${_created}" -eq 0 ]; then
      if [ -n "${_pat}" ]; then
        grep -Ev "^export (${_pat})=" "${env_file}" || true
      else
        cat "${env_file}"
      fi
    else
      printf 'export AIHC_ENV_OK=1\n'
    fi
    for _v in "$@"; do
      case "${_v}" in
        HF_TOKEN|HUGGING_FACE_TOKEN|WANDB_API_KEY) continue ;;
      esac
      _val="$(printenv "${_v}" 2>/dev/null || true)"
      if [ -n "${_val}" ]; then printf 'export %s=%q\n' "${_v}" "${_val}"; fi
    done
  } > "${_tmp_file}" && mv -f "${_tmp_file}" "${env_file}" || {
    rm -f "${_tmp_file}"
    return 1
  }
}

_aihc_init_env "qwen-megatron-gke" 20 "CLUSTER_NAME" \
  PROJECT_ID REGION ZONE CLUSTER_NAME BUCKET_NAME RESERVATION_NAME \
  CLUSTER_TOOLKIT_VERSION NODE_COUNT AUTHORIZED_CIDR
# [END hypercomputer_gpu_train_qwen_megatron_gke_env]
