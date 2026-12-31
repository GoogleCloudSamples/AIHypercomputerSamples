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

gcloud config set project "${PROJECT:?}"
gcloud auth application-default set-quota-project "${PROJECT:?}" || true

echo "[$(date)] ==================== Installing Prerequisites ===================="
# [START hypercomputer_tpu_sft_gcluster_install_dependencies_v2]
install_cluster_toolkit_prereqs() {
  curl -fsSL --retry 3 -H "Authorization: Bearer ${HF_TOKEN:?}" "https://huggingface.co/api/whoami-v2" >/dev/null || return 1
  if [ "${USE_FLEX_START:-false}" != "true" ] && [ "${USE_SPOT:-false}" != "true" ]; then
    case "${RESERVATION:-}" in
      ""|YOUR_*|none|*/*) ;;
      *)
        gcloud compute reservations describe "${RESERVATION}" --zone="${ZONE:?}" --project="${PROJECT:?}" >/dev/null || return 1
        ;;
    esac
  fi

  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)              BUNDLE="gcluster_bundle_linux_amd64.tgz" ;;
    Linux-aarch64|Linux-arm64) BUNDLE="gcluster_bundle_linux_arm64.tgz" ;;
    Darwin-x86_64)             BUNDLE="gcluster_bundle_mac_amd64.tgz" ;;
    Darwin-arm64)              BUNDLE="gcluster_bundle_mac_arm64.tgz" ;;
    *) echo "Unsupported platform: $(uname -s)-$(uname -m)" >&2; return 1 ;;
  esac

  _expected_bp="examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml"
  _ver_num="${CLUSTER_TOOLKIT_VERSION:?}"
  _ver_num="${_ver_num#v}"
  _ver_re="$(printf '%s' "${_ver_num}" | sed 's/[.[\*^$()+?{|]/\\&/g')"
  if [ "$(basename "$PWD")" = "cluster-toolkit" ]; then
    _ctk_dir="."
  else
    _ctk_dir="cluster-toolkit"
  fi
  if [ -e "${_ctk_dir}/.git" ]; then
    echo "Error: '${_ctk_dir}' is a git checkout; change to a clean working directory." >&2
    return 1
  fi
  if [ "${_ctk_dir}" != "." ]; then
    mkdir -p "${_ctk_dir}" || return 1
  fi

  _needs_download=1
  if [ -x "${_ctk_dir}/gcluster" ] && [ -f "${_ctk_dir}/${_expected_bp}" ] && \
     [ -d "${_ctk_dir}/examples" ] && [ -d "${_ctk_dir}/community" ]; then
    if _installed_ver="$("${_ctk_dir}/gcluster" --version 2>/dev/null)"; then
      if printf '%s\n' "${_installed_ver}" | LC_ALL=C grep -Eq "(^|[^0-9.])v?${_ver_re}([^0-9.-]|$)"; then
        _needs_download=0
      elif printf '%s\n' "${_installed_ver}" | LC_ALL=C grep -Fq "(official binary distribution)"; then
        _marker_ver="$(cat "${_ctk_dir}/.ctk_version" 2>/dev/null || true)"
        if [ "${_marker_ver}" = "${CLUSTER_TOOLKIT_VERSION}" ]; then
          _needs_download=0
        fi
      fi
    fi
  fi

  if [ "${_needs_download}" -eq 1 ]; then
    _tmp_tgz="$(mktemp "${_ctk_dir}/.gcluster_bundle.XXXXXX")" || return 1
    if ! curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o "${_tmp_tgz}" \
        "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${CLUSTER_TOOLKIT_VERSION}/${BUNDLE}"; then
      rm -f "${_tmp_tgz}"
      return 1
    fi
    if ! tar -xzf "${_tmp_tgz}" -C "${_ctk_dir}"; then
      rm -f "${_tmp_tgz}"
      return 1
    fi
    rm -f "${_tmp_tgz}"
  fi

  if [ "${_ctk_dir}" != "." ]; then
    cd "./${_ctk_dir}" || return 1
  fi
  if [ ! -f "${_expected_bp}" ] || [ ! -d examples ] || [ ! -d community ]; then
    echo "Error: Cluster Toolkit bundle in $PWD is missing expected blueprint or directories." >&2
    return 1
  fi
  _final_ver="$(./gcluster --version)" || return 1
  printf '%s\n' "${_final_ver}"
  if ! printf '%s\n' "${_final_ver}" | LC_ALL=C grep -Eq "(^|[^0-9.])v?${_ver_re}([^0-9.-]|$)" && \
     ! printf '%s\n' "${_final_ver}" | LC_ALL=C grep -Fq "(official binary distribution)"; then
    echo "Error: expected Cluster Toolkit ${CLUSTER_TOOLKIT_VERSION}, got: ${_final_ver}" >&2
    return 1
  fi
  if [ "${_needs_download}" -eq 1 ]; then
    printf '%s\n' "${CLUSTER_TOOLKIT_VERSION}" > .ctk_version || return 1
  fi
}
install_cluster_toolkit_prereqs
# [END hypercomputer_tpu_sft_gcluster_install_dependencies_v2]
cp -r gcluster examples community ..

echo "[$(date)] ==================== Prerequisites Installed ===================="
