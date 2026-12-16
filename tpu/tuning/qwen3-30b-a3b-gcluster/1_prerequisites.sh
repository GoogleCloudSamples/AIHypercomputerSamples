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

echo "[$(date)] ==================== Installing Prerequisites ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_install_dependencies_v2]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "pt-cuj-003-qwen"; then
  _preflight_ok=1
  for _tool in gcloud kubectl curl tar python3; do
    if ! command -v "${_tool}" >/dev/null 2>&1; then
      printf 'Error: required CLI tool "%s" is not installed or not in PATH.\n' "${_tool}" >&2
      _preflight_ok=0
    fi
  done

  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)              BUNDLE="gcluster_bundle_linux_amd64.tgz" ;;
    Linux-aarch64|Linux-arm64) BUNDLE="gcluster_bundle_linux_arm64.tgz" ;;
    Darwin-x86_64)             BUNDLE="gcluster_bundle_mac_amd64.tgz" ;;
    Darwin-arm64)              BUNDLE="gcluster_bundle_mac_arm64.tgz" ;;
    *)
      printf 'Error: unsupported platform %s-%s.\n' "$(uname -s)" "$(uname -m)" >&2
      BUNDLE=""
      _preflight_ok=0
      ;;
  esac

  case "${HF_TOKEN:-}" in
    ""|YOUR_*|*[[:space:]]*)
      printf 'Error: HF_TOKEN is unset, contains whitespace, or uses an unreplaced placeholder. Export HF_TOKEN in this terminal first.\n' >&2
      _preflight_ok=0
      ;;
  esac

  if [ "${_preflight_ok}" -ne 1 ]; then
    false
  else
    curl -fsSL --retry 5 \
      "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${CLUSTER_TOOLKIT_VERSION:?}/${BUNDLE:?}" \
      | tar -xz
    ./gcluster --version

    # Preflight checks before the 15-25 minute cluster deployment
    if ! gcloud projects describe "${PROJECT:?}" --format="value(projectId)" >/dev/null; then
      printf 'Error: cannot access project %s. Check authentication and PROJECT.\n' "${PROJECT}" >&2
      false
    elif [ -n "${RESERVATION:-}" ] && ! gcloud compute reservations describe "${RESERVATION}" \
      --zone="${ZONE:?}" --project="${PROJECT:?}" --format="value(name,status)"; then
      printf 'Error: could not verify reservation %s in zone %s of project %s (check name, zone, or compute.reservations.get IAM permission above).\n' "${RESERVATION}" "${ZONE}" "${PROJECT}" >&2
      false
    elif ! curl -fsSL --retry 3 -H "Authorization: Bearer ${HF_TOKEN}" \
      "https://huggingface.co/api/whoami-v2" >/dev/null; then
      printf 'Error: HF_TOKEN authentication failed against Hugging Face API.\n' >&2
      false
    elif ! curl -fsSL --retry 3 -H "Authorization: Bearer ${HF_TOKEN}" \
      "https://huggingface.co/api/models/Qwen/Qwen3-30B-A3B-Instruct-2507" >/dev/null; then
      printf 'Error: cannot access Qwen/Qwen3-30B-A3B-Instruct-2507 with the provided HF_TOKEN.\n' >&2
      false
    else
      echo "Preflight checks passed (gcluster ${CLUSTER_TOOLKIT_VERSION}, project, reservation, and Hugging Face access)."
    fi
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_install_dependencies_v2]
echo "[$(date)] ==================== Prerequisites Installed ===================="
