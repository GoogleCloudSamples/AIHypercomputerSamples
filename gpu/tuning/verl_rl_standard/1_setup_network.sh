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

# Preflight verification: confirm HF_TOKEN is valid and reservation exists in NODE_ZONE
# [START hypercomputer_gpu_train_ray_verl_std_preflight]
(
  set -e
  curl -fsS --retry 2 --connect-timeout 10 --max-time 20 \
    -H "Authorization: Bearer ${HF_TOKEN:?Set HF_TOKEN first}" \
    https://huggingface.co/api/whoami-v2 >/dev/null
  if [ -n "${RESERVATION:-}" ]; then
    res_project="${PROJECT_ID:?Set PROJECT_ID first}"
    res_name="${RESERVATION%%/*}"
    if [[ "${RESERVATION}" == projects/*/reservations/* ]]; then
      res_project="$(printf '%s' "${RESERVATION}" | cut -d/ -f2)"
      res_name="$(printf '%s' "${RESERVATION}" | cut -d/ -f4)"
    fi
    gcloud compute reservations describe "${res_name}" \
      --zone="${NODE_ZONE:?Set NODE_ZONE first}" \
      --project="${res_project}" >/dev/null
  fi
  echo "Preflight checks passed."
)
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
(
  pids=()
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
  failed=0
  for pid in ${pids[@]+"${pids[@]}"}; do
    wait "${pid}" || failed=1
  done
  [ "${failed}" -eq 0 ]
)
# [END hypercomputer_gpu_train_ray_verl_std_create_rdma_subs]

echo "GVNIC Network setup complete: ${GVNIC_NETWORK_PREFIX}-net"
echo "RDMA Network setup complete: ${RDMA_NETWORK_PREFIX}-net"
