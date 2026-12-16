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

# Preflight verification: confirm reservation exists in region and HF_TOKEN is valid
# [START hypercomputer_gpu_train_ray_verl_auto_preflight]
_verl_auto_preflight() {
  if [ -z "${HF_TOKEN:-}" ] || [[ "${HF_TOKEN}" == YOUR_* ]]; then
    echo "Error: HF_TOKEN is empty or unreplaced. Export HF_TOKEN before continuing." >&2
    return 1
  fi
  if ! curl -fsS --retry 2 --connect-timeout 10 --max-time 20 \
    -H "Authorization: Bearer ${HF_TOKEN}" \
    https://huggingface.co/api/whoami-v2 >/dev/null; then
    echo "Error: HF_TOKEN authentication failed against Hugging Face (whoami-v2)." >&2
    return 1
  fi
  if [ -n "${RESERVATION:-}" ] && [[ "${RESERVATION}" != YOUR_* ]]; then
    local res_project="${PROJECT_ID}"
    local res_name="${RESERVATION%%/*}"
    if [[ "${RESERVATION}" == projects/*/reservations/* ]]; then
      res_project="$(printf '%s' "${RESERVATION}" | cut -d/ -f2)"
      res_name="$(printf '%s' "${RESERVATION}" | cut -d/ -f4)"
    fi
    local _res_out=""
    if ! _res_out="$(gcloud compute reservations list \
      --project="${res_project}" \
      --filter="name=${res_name} AND zone~/${CONTROL_PLANE_REGION}-[a-z0-9-]+$" \
      --format="value(name)" 2>&1)"; then
      case "${_res_out}" in
        *403*|*PERMISSION_DENIED*|*permission*)
          echo "Error: Missing permission to list reservations in project '${res_project}' (grant roles/compute.viewer for compute.reservations.list)." >&2
          ;;
        *)
          echo "Error: Failed to verify reservation '${res_name}' in region '${CONTROL_PLANE_REGION}' (project '${res_project}')." >&2
          ;;
      esac
      echo "${_res_out}" >&2
      return 1
    fi
    if [ -z "${_res_out}" ]; then
      echo "Error: Reservation '${res_name}' not found in region '${CONTROL_PLANE_REGION}' (project '${res_project}')." >&2
      echo "Run 'gcloud compute reservations list --project=${res_project}' to inspect active reservations." >&2
      return 1
    fi
  fi
  echo "Preflight checks passed (Hugging Face token and reservation verified)."
}
{ [ "${AIHC_ENV_OK:-}" = "1" ] || . "${HOME}/.config/aihypercomputer/pt-cuj-008-autopilot.env"; } && \
  _aihc_require_env "pt-cuj-008-autopilot" && \
  _verl_auto_preflight
# [END hypercomputer_gpu_train_ray_verl_auto_preflight]

# Create an Autopilot cluster on Rapid channel (required for DRANET in some versions)
# We also enable-ray-operator as in the original script.
echo "Creating Autopilot cluster ${CLUSTER_NAME}..."
# [START hypercomputer_gpu_train_ray_verl_auto_create_cluster]
gcloud container clusters create-auto "${CLUSTER_NAME}" \
    --location="${CONTROL_PLANE_REGION}" \
    --project="${PROJECT_ID}" \
    --release-channel=rapid \
    --enable-ray-operator
# [END hypercomputer_gpu_train_ray_verl_auto_create_cluster]

# Get credentials for your cluster:
# [START hypercomputer_gpu_train_ray_verl_auto_get_creds]
{ [ "${AIHC_ENV_OK:-}" = "1" ] || . "${HOME}/.config/aihypercomputer/pt-cuj-008-autopilot.env"; } && \
  _aihc_require_env "pt-cuj-008-autopilot" && \
  gcloud container clusters get-credentials "${CLUSTER_NAME}" \
    --location="${CONTROL_PLANE_REGION}" \
    --project="${PROJECT_ID}"
# [END hypercomputer_gpu_train_ray_verl_auto_get_creds]

echo "Autopilot cluster ${CLUSTER_NAME} created and credentials configured."
