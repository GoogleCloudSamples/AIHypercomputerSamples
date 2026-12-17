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
curl -fsS --retry 2 --max-time 20 \
  -H "Authorization: Bearer ${HF_TOKEN:?Set HF_TOKEN first}" \
  https://huggingface.co/api/whoami-v2 >/dev/null
if [ -n "${RESERVATION:-}" ]; then
  RES_PROJECT="${PROJECT_ID:?Set PROJECT_ID first}"
  RES_NAME="${RESERVATION%%/*}"
  if [[ "${RESERVATION}" == projects/*/reservations/* ]]; then
    RES_PROJECT="$(printf '%s' "${RESERVATION}" | cut -d/ -f2)"
    RES_NAME="$(printf '%s' "${RESERVATION}" | cut -d/ -f4)"
  fi
  gcloud compute reservations describe "${RES_NAME}" \
    --zone="${NODE_ZONE:?Set NODE_ZONE first}" \
    --project="${RES_PROJECT}" >/dev/null
fi
# [END hypercomputer_gpu_train_ray_verl_std_preflight]

# Create a VPC network for the gVNIC interface:
echo "Creating VPC network ${GVNIC_NETWORK_PREFIX}-net..."
  
# [START hypercomputer_gpu_train_ray_verl_std_create_gvnic_net]
gcloud compute networks create ${GVNIC_NETWORK_PREFIX}-net \
  --subnet-mode=custom \
  --project=${PROJECT_ID}

gcloud compute networks subnets create ${GVNIC_NETWORK_PREFIX}-sub \
  --network=${GVNIC_NETWORK_PREFIX}-net \
  --region=${CONTROL_PLANE_REGION} \
  --range=192.168.0.0/24 \
  --project=${PROJECT_ID}

gcloud compute firewall-rules create ${GVNIC_NETWORK_PREFIX}-internal \
  --network=${GVNIC_NETWORK_PREFIX}-net \
  --action=ALLOW \
  --rules=tcp:0-65535,udp:0-65535,icmp \
  --source-ranges=192.168.0.0/16 \
  --project=${PROJECT_ID}
# [END hypercomputer_gpu_train_ray_verl_std_create_gvnic_net]


# Create a VPC network and subnets for RDMA with 8 subnets for 8 GPUs:
# [START hypercomputer_gpu_train_ray_verl_std_create_rdma_net]
gcloud compute networks create ${RDMA_NETWORK_PREFIX}-net \
  --network-profile=${NODE_ZONE}-vpc-roce \
  --subnet-mode=custom \
  --project=${PROJECT_ID}
# [END hypercomputer_gpu_train_ray_verl_std_create_rdma_net]

echo "Creating RDMA subnets..."
# [START hypercomputer_gpu_train_ray_verl_std_create_rdma_subs]
(
  pids=()
  for N in $(seq 0 7); do
    if ! gcloud compute networks subnets describe "${RDMA_NETWORK_PREFIX}-sub-${N}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      gcloud compute networks subnets create "${RDMA_NETWORK_PREFIX}-sub-${N}" \
        --network="${RDMA_NETWORK_PREFIX}-net" \
        --region="${CONTROL_PLANE_REGION}" \
        --range="192.168.$((N+1)).0/24" \
        --project="${PROJECT_ID}" &
      pids+=("$!")
    else
      echo "Subnet ${RDMA_NETWORK_PREFIX}-sub-${N} already exists."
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
