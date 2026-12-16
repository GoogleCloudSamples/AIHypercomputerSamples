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

echo "[$(date)] ==================== Storage setup started. ===================="

echo "[$(date)] ==================== Creating Cloud Storage bucket... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_create_bucket]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "pt-cuj-003-qwen"; then
  if gcloud storage buckets describe "gs://${GCS_BUCKET:?}" --project="${PROJECT:?}" >/dev/null 2>&1; then
    echo "Cloud Storage bucket gs://${GCS_BUCKET} already exists in project ${PROJECT}."
  else
    gcloud storage buckets create "gs://${GCS_BUCKET:?}" \
      --project="${PROJECT:?}" \
      --location="${REGION:?}" \
      --uniform-bucket-level-access
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_create_bucket]
echo "[$(date)] ==================== Cloud Storage bucket created. ===================="
echo "[$(date)] ==================== Storage setup finished. ===================="
