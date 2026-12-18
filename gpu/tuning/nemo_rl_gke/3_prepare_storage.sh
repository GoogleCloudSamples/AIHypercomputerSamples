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

set -euo pipefail

echo "[$(date)] ========== Creating reserved IP range for Lustre... =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_ip_range_create]
gcloud compute addresses create ${LUSTRE_NAME}-range \
    --global --purpose=VPC_PEERING \
    --prefix-length=20 --network=${NETWORK}
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_ip_range_create]

echo "[$(date)] ========== Creating VPC peering connection... =========="
connect_vpc_peering() {
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_connect_vpc_peering]
gcloud services vpc-peerings connect \
    --service=servicenetworking.googleapis.com \
    --ranges=${LUSTRE_NAME}-range \
    --network=${NETWORK}
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_connect_vpc_peering]
}

# If a leftover peering exists, update it to use the Lustre range instead
if ! output=$(connect_vpc_peering 2>&1); then
  echo "${output}"
  if [[ "${output}" != *"Cannot modify allocated ranges"* ]]; then
    exit 1
  fi
  echo "Existing VPC peering found, updating it to use ${LUSTRE_NAME}-range..."
  gcloud services vpc-peerings update \
      --service=servicenetworking.googleapis.com \
      --ranges=${LUSTRE_NAME}-range \
      --network=${NETWORK} \
      --force
else
  echo "${output}"
fi

echo "[$(date)] ========== Allowing Lustre traffic from the reserved IP range... =========="
# Not strictly required, but recommended by the Managed Lustre docs
# so the server can connect back to client, e.g. on reconnect.
LUSTRE_CIDR_RANGE=$(gcloud compute addresses describe ${LUSTRE_NAME}-range \
    --global --format="value[separator=/](address, prefixLength)")

gcloud compute firewall-rules create ${NETWORK}-allow-lustre \
    --network=${NETWORK} \
    --direction=INGRESS \
    --action=ALLOW \
    --rules=tcp:988,tcp:6988 \
    --source-ranges=${LUSTRE_CIDR_RANGE}

echo "[$(date)] ========== Checking Managed Lustre quota in ${LUSTRE_ZONE}... =========="
LUSTRE_CAPACITY_GIB=18000
if LUSTRE_CAPACITY_QUOTA=$(gcloud beta quotas info list \
    --service=lustre.googleapis.com \
    --project="${PROJECT_ID}" \
    --flatten="dimensionsInfos[]" \
    --filter="quotaId=Capacity AND dimensionsInfos.applicableLocations=${LUSTRE_ZONE}" \
    --format="value(dimensionsInfos.details.value)" < /dev/null); then
    LUSTRE_CAPACITY_QUOTA="$(echo "${LUSTRE_CAPACITY_QUOTA}" | head -n 1)"
    if [[ ! "${LUSTRE_CAPACITY_QUOTA}" =~ ^-?[0-9]+$ ]]; then
        echo "Warning: No Managed Lustre capacity quota reported for ${LUSTRE_ZONE}. Skipping the quota check." >&2
    # A value of -1 means unlimited.
    elif [[ "${LUSTRE_CAPACITY_QUOTA}" -ge 0 && "${LUSTRE_CAPACITY_QUOTA}" -lt "${LUSTRE_CAPACITY_GIB}" ]]; then
        echo "Error: Insufficient Managed Lustre capacity quota in ${LUSTRE_ZONE} (available quota: ${LUSTRE_CAPACITY_QUOTA} GiB, required: ${LUSTRE_CAPACITY_GIB} GiB)." >&2
        exit 1
    fi
else
    echo "Warning: Could not read Managed Lustre quota for ${LUSTRE_ZONE}. Check whether cloudquotas.googleapis.com is enabled. Skipping the quota check." >&2
fi

echo "[$(date)] ========== Creating a Managed Lustre instance in ${LUSTRE_ZONE}... =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_create]
gcloud lustre instances create ${LUSTRE_NAME} \
    --per-unit-storage-throughput=500 \
    --capacity-gib=18000 \
    --filesystem=lustrefs \
    --location=${LUSTRE_ZONE} \
    --network=projects/${PROJECT_ID}/global/networks/${NETWORK} \
    --gke-support-enabled
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_create]

# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_ip_export]
export LUSTRE_IP=$(gcloud lustre instances describe ${LUSTRE_NAME} \
    --location=${LUSTRE_ZONE} --format="value(mountPoint)" | awk -F'@' '{print $1}')
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_ip_export]

echo "[$(date)] ========== Creating a Persistent Volume for Lustre... =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_pv_create]
envsubst < lustre-pv.yaml | kubectl apply -f -
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_pv_create]

echo "[$(date)] ========== Creating a Persistent Volume Claim for Lustre... =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_pvc_create]
kubectl apply -f lustre-pvc.yaml
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_pvc_create]