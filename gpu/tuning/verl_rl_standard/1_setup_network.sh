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

# Preflight verification: confirm reservation exists in NODE_ZONE and HF_TOKEN is valid
# [START hypercomputer_gpu_train_ray_verl_std_preflight]
_verl_std_preflight() {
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
    local _res_err=""
    if ! _res_err="$(gcloud compute reservations describe "${res_name}" \
      --zone="${NODE_ZONE}" \
      --project="${res_project}" 2>&1 >/dev/null)"; then
      case "${_res_err}" in
        *403*|*PERMISSION_DENIED*|*permission*)
          echo "Error: Missing permission to inspect reservation '${res_name}' in zone '${NODE_ZONE}' (project '${res_project}'). Grant roles/compute.viewer (compute.reservations.get)." >&2
          ;;
        *)
          echo "Error: Reservation '${res_name}' not found in zone '${NODE_ZONE}' (project '${res_project}')." >&2
          echo "Run 'gcloud compute reservations list --project=${res_project}' to verify the reservation name and zone." >&2
          ;;
      esac
      echo "${_res_err}" >&2
      return 1
    fi
  fi
  echo "Preflight checks passed (Hugging Face token and reservation verified)."
}
{ [ "${AIHC_ENV_OK:-}" = "1" ] || . "${HOME}/.config/aihypercomputer/pt-cuj-008-standard.env"; } && \
  _aihc_require_env "pt-cuj-008-standard" && \
  _verl_std_preflight
# [END hypercomputer_gpu_train_ray_verl_std_preflight]

# Create a VPC network for the gVNIC interface:
echo "Creating VPC network ${GVNIC_NETWORK_PREFIX}-net..."

# [START hypercomputer_gpu_train_ray_verl_std_create_gvnic_net]
if ! gcloud compute networks describe "${GVNIC_NETWORK_PREFIX}-net" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud compute networks create "${GVNIC_NETWORK_PREFIX}-net" \
    --subnet-mode=custom \
    --project="${PROJECT_ID}"
else
  echo "Network ${GVNIC_NETWORK_PREFIX}-net already exists."
fi

if ! gcloud compute networks subnets describe "${GVNIC_NETWORK_PREFIX}-sub" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud compute networks subnets create "${GVNIC_NETWORK_PREFIX}-sub" \
    --network="${GVNIC_NETWORK_PREFIX}-net" \
    --region="${CONTROL_PLANE_REGION}" \
    --range=192.168.0.0/24 \
    --project="${PROJECT_ID}"
else
  echo "Subnet ${GVNIC_NETWORK_PREFIX}-sub already exists."
fi

if ! gcloud compute firewall-rules describe "${GVNIC_NETWORK_PREFIX}-internal" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud compute firewall-rules create "${GVNIC_NETWORK_PREFIX}-internal" \
    --network="${GVNIC_NETWORK_PREFIX}-net" \
    --action=ALLOW \
    --rules=tcp:0-65535,udp:0-65535,icmp \
    --source-ranges=192.168.0.0/16 \
    --project="${PROJECT_ID}"
else
  echo "Firewall rule ${GVNIC_NETWORK_PREFIX}-internal already exists."
fi
# [END hypercomputer_gpu_train_ray_verl_std_create_gvnic_net]


# Create a VPC network and subnets for RDMA with 8 subnets for 8 GPUs:
# [START hypercomputer_gpu_train_ray_verl_std_create_rdma_net]
if ! gcloud compute networks describe "${RDMA_NETWORK_PREFIX}-net" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud compute networks create "${RDMA_NETWORK_PREFIX}-net" \
    --network-profile="${NODE_ZONE}-vpc-roce" \
    --subnet-mode=custom \
    --project="${PROJECT_ID}"
else
  echo "Network ${RDMA_NETWORK_PREFIX}-net already exists."
fi
# [END hypercomputer_gpu_train_ray_verl_std_create_rdma_net]

echo "Creating RDMA subnets..."
# [START hypercomputer_gpu_train_ray_verl_std_create_rdma_subs]
_create_rdma_subnets() {
  local pids=()
  local n pid failed=0
  for n in $(seq 0 7); do
    if ! gcloud compute networks subnets describe "${RDMA_NETWORK_PREFIX}-sub-${n}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      gcloud compute networks subnets create "${RDMA_NETWORK_PREFIX}-sub-${n}" \
        --network="${RDMA_NETWORK_PREFIX}-net" \
        --region="${CONTROL_PLANE_REGION}" \
        --range="192.168.$((n+1)).0/24" \
        --project="${PROJECT_ID}" &
      pids+=("$!")
    else
      echo "Subnet ${RDMA_NETWORK_PREFIX}-sub-${n} already exists."
    fi
  done
  for pid in ${pids[@]+"${pids[@]}"}; do
    if ! wait "${pid}"; then
      failed=1
    fi
  done
  if [ "${failed}" -ne 0 ]; then
    echo "Error: One or more RDMA subnets failed to create." >&2
    return 1
  fi
}
_create_rdma_subnets
# [END hypercomputer_gpu_train_ray_verl_std_create_rdma_subs]

echo "GVNIC Network setup complete: ${GVNIC_NETWORK_PREFIX}-net"
echo "RDMA Network setup complete: ${RDMA_NETWORK_PREFIX}-net"
