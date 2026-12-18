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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "[$(date)] ========== Deleting Ray cluster =========="
helm delete ray-cluster || true

echo "[$(date)] ========== Deleting GKE cluster =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_gke_cluster_cleanup]
gcloud container clusters delete ${CLUSTER_NAME} \
    --location=${CONTROL_PLANE_REGION} \
    --quiet || true
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_gke_cluster_cleanup]

echo "[$(date)] ========== Deleting the Lustre filesystem =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_cleanup]
gcloud lustre instances delete ${LUSTRE_NAME} \
    --location=${LUSTRE_ZONE} \
    --quiet || true
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_cleanup]

echo "[$(date)] ========== Deleting VPC peering =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_vpc_peering_cleanup]
gcloud services vpc-peerings delete \
    --service=servicenetworking.googleapis.com \
    --network=${NETWORK} \
    --quiet || true
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_vpc_peering_cleanup]

echo "[$(date)] ========== Deleting the Lustre private IP address range =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_ip_cleanup]
gcloud compute addresses delete ${LUSTRE_NAME}-range --global --quiet || true
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_lustre_ip_cleanup]

# Make sure the IP range is deleted
for i in {1..5}; do
  if ! gcloud compute addresses describe ${LUSTRE_NAME}-range --global >/dev/null 2>&1; then
    echo "IP range ${LUSTRE_NAME}-range is deleted."
    break
  fi
  if [ "${i}" -eq 5 ]; then
    echo "Warning: IP range ${LUSTRE_NAME}-range still exists. Delete it manually." >&2
    break
  fi
  echo "IP range ${LUSTRE_NAME}-range still exists, retrying delete in 30 seconds (attempt ${i}/5)..."
  sleep 30
  gcloud compute addresses delete ${LUSTRE_NAME}-range --global --quiet || true
done

echo "[$(date)] ========== Deleting RDMA and GVNIC subnets =========="
# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_subnets_cleanup]
gcloud compute networks subnets delete ${GVNIC_NETWORK_PREFIX}-sub \
    --region=${CONTROL_PLANE_REGION} \
    --quiet || true

for N in $(seq 0 7); do
  gcloud compute networks subnets delete ${RDMA_NETWORK_PREFIX}-sub-$N \
    --region=${CONTROL_PLANE_REGION} --quiet || true &
done
wait
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_subnets_cleanup]

# [START hypercomputer_gpu_tune_gemma3_27b_nemo_rl_fwrules_and_network_cleanup]
echo "[$(date)] ========== Deleting firewall rules and networks =========="

NETWORKS=(
    "${RDMA_NETWORK_PREFIX}-net"
    "${GVNIC_NETWORK_PREFIX}-net"
    "${NETWORK}"
)

for NW in "${NETWORKS[@]}"; do

  # Skip if empty, named 'default', or not starting with a lowercase letter (invalid resource name)
  if [[ "${NW}" == "default" || ! "${NW}" =~ ^[a-z] ]]; then
    echo "Skipping protected/invalid network: '${NW}'"
    continue
  fi

  echo "========== Deleting firewall rules for ${NW} =========="
  while true; do
      rules=$(gcloud compute firewall-rules list \
        --filter="network:${NW}" \
        --format="value(name)" \
        --project="${PROJECT_ID}")

        if [[ -z "${rules}" ]]; then
          echo "No firewall rules remain for ${NW}"
          break
        fi

        for rule in ${rules}; do
          echo "Deleting firewall rule ${rule}..."
          gcloud compute firewall-rules delete "${rule}" --project="${PROJECT_ID}" --quiet || true
        done

        sleep 3
      done

      echo "[$(date)] ========== Deleting network ${NW} =========="
      gcloud compute networks delete ${NW} --quiet || true
done
# [END hypercomputer_gpu_tune_gemma3_27b_nemo_rl_fwrules_and_network_cleanup]

echo "[$(date)] ========== Deleting local files =========="
rm -rf "${SCRIPT_DIR}/kubernetes-engine-samples"

echo "[$(date)] ========== Cleanup Complete =========="
