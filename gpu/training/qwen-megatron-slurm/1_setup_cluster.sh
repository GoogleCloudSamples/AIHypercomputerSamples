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

echo "Downloading Cluster Toolkit ${CLUSTER_TOOLKIT_VERSION:?}..."
if [[ ! -x "cluster-toolkit/gcluster" ]]; then
# [START hypercomputer_gpu_train_qwen_megatron_slurm_toolkit_download]
(
  set -euo pipefail
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)              BUNDLE="gcluster_bundle_linux_amd64.tgz" ;;
    Linux-aarch64|Linux-arm64) BUNDLE="gcluster_bundle_linux_arm64.tgz" ;;
    Darwin-x86_64)             BUNDLE="gcluster_bundle_mac_amd64.tgz" ;;
    Darwin-arm64)              BUNDLE="gcluster_bundle_mac_arm64.tgz" ;;
    *) echo "Unsupported platform: $(uname -s)-$(uname -m)" >&2; exit 1 ;;
  esac
  mkdir -p cluster-toolkit
  curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${CLUSTER_TOOLKIT_VERSION:?}/${BUNDLE:?}" \
    | tar -xz -C cluster-toolkit
) && cd cluster-toolkit && ./gcluster --version
# [END hypercomputer_gpu_train_qwen_megatron_slurm_toolkit_download]
else
  echo "Cluster Toolkit already downloaded in ./cluster-toolkit."
  cd cluster-toolkit
  ./gcluster --version
fi

echo "Creating the versioned Cloud Storage bucket for Terraform state..."
if gcloud storage buckets describe "gs://${BUCKET_NAME:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  echo "Bucket gs://${BUCKET_NAME} already exists. Ensuring versioning is enabled..."
  gcloud storage buckets update "gs://${BUCKET_NAME}" --versioning || {
    sleep 5
    gcloud storage buckets update "gs://${BUCKET_NAME}" --versioning
  }
else
# [START hypercomputer_gpu_train_qwen_megatron_slurm_tf_bucket_create]
# Create versioned bucket for Terraform state
gcloud storage buckets create "gs://${BUCKET_NAME:?}" \
  --project="${PROJECT_ID:?}" \
  --location="${REGION:?}" \
  --default-storage-class=STANDARD \
  --uniform-bucket-level-access
gcloud storage buckets update "gs://${BUCKET_NAME:?}" --versioning || {
  sleep 5
  gcloud storage buckets update "gs://${BUCKET_NAME:?}" --versioning
}
# [END hypercomputer_gpu_train_qwen_megatron_slurm_tf_bucket_create]
fi

echo "Creating the unversioned Cloud Storage bucket for checkpoint archival..."
if gcloud storage buckets describe "gs://${ARCHIVE_BUCKET:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  echo "Bucket gs://${ARCHIVE_BUCKET} already exists. Ensuring IAM binding is configured..."
  PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID:?}" --format='value(projectNumber)')"
  gcloud storage buckets add-iam-policy-binding "gs://${ARCHIVE_BUCKET}" \
    --member="serviceAccount:${PROJECT_NUMBER:?}-compute@developer.gserviceaccount.com" \
    --role="roles/storage.objectUser" || {
    sleep 5
    gcloud storage buckets add-iam-policy-binding "gs://${ARCHIVE_BUCKET}" \
      --member="serviceAccount:${PROJECT_NUMBER:?}-compute@developer.gserviceaccount.com" \
      --role="roles/storage.objectUser"
  }
else
# [START hypercomputer_gpu_train_qwen_megatron_slurm_archive_bucket_create]
# Create unversioned bucket for checkpoint archival
gcloud storage buckets create "gs://${ARCHIVE_BUCKET:?}" \
  --project="${PROJECT_ID:?}" \
  --location="${REGION:?}" \
  --default-storage-class=STANDARD \
  --uniform-bucket-level-access
# Grant the Compute Engine default service account write access to the archive bucket
PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID:?}" --format='value(projectNumber)')"
gcloud storage buckets add-iam-policy-binding "gs://${ARCHIVE_BUCKET:?}" \
  --member="serviceAccount:${PROJECT_NUMBER:?}-compute@developer.gserviceaccount.com" \
  --role="roles/storage.objectUser" || {
  sleep 5
  gcloud storage buckets add-iam-policy-binding "gs://${ARCHIVE_BUCKET:?}" \
    --member="serviceAccount:${PROJECT_NUMBER:?}-compute@developer.gserviceaccount.com" \
    --role="roles/storage.objectUser"
}
# [END hypercomputer_gpu_train_qwen_megatron_slurm_archive_bucket_create]
fi

if [[ -z "${LUSTRE_ZONE:-}" || "${LUSTRE_ZONE}" == "YOUR_LUSTRE_ZONE" ]]; then
  export LUSTRE_ZONE="${ZONE:?}"
fi
echo "Checking Managed Lustre visibility in ${LUSTRE_ZONE:-${ZONE:?}}..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_lustre_preflight]
(
  set -euo pipefail
  # Verify the target Managed Lustre zone is visible in this project
  TARGET_LUSTRE_ZONE="${LUSTRE_ZONE:-${ZONE:?}}"
  ALL_LUSTRE_ZONES="$(gcloud lustre locations list \
    --project="${PROJECT_ID:?}" \
    --format="value(locationId)")"
  if ! grep -Fxq "${TARGET_LUSTRE_ZONE}" <<< "${ALL_LUSTRE_ZONES}"; then
    echo "ERROR: Managed Lustre is not visible in ${TARGET_LUSTRE_ZONE} for project ${PROJECT_ID}." >&2
    REGION_ZONES="$(grep -E "^${REGION:?}-" <<< "${ALL_LUSTRE_ZONES}" || true)"
    echo "Available Managed Lustre zones in ${REGION}: ${REGION_ZONES:-none (run 'gcloud lustre locations list --project=${PROJECT_ID}' to inspect other regions)}" >&2
    echo "Export LUSTRE_ZONE=\"<listed-zone>\" (confirm >=36,000 GiB Capacity and >=18 GBps Throughput quota — listed zones can still have 0 quota; otherwise pick a nearby region with quota), then re-run this check; the deployment configuration step applies LUSTRE_ZONE automatically." >&2
    exit 1
  fi
  echo "Verified: Managed Lustre is visible in ${TARGET_LUSTRE_ZONE} (confirm >=36,000 GiB Capacity and >=18 GBps Throughput quota in IAM & Admin > Quotas before deploying)."
)
# [END hypercomputer_gpu_train_qwen_megatron_slurm_lustre_preflight]

echo "Configuring the Cluster Toolkit deployment file..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_deployment_configure]
# Generate Cluster Toolkit deployment configuration
cat <<EOF > examples/machine-learning/a4-highgpu-8g/a4high-slurm-deployment.yaml
terraform_backend_defaults:
  type: gcs
  configuration:
    bucket: ${BUCKET_NAME:?}
vars:
  project_id: ${PROJECT_ID:?}
  deployment_name: ${CLUSTER_NAME:?}
  region: ${REGION:?}
  zone: ${ZONE:?}
  a4h_cluster_size: ${NODE_COUNT:?}
  a4h_reservation_name: ${RESERVATION_NAME:?}
  lustre_size_gib: ${LUSTRE_SIZE_GIB:?}
  network_address_range: 172.24.0.0/16
  primary_subnet: 172.24.0.0/20
  secondary_subnet: 172.24.16.0/20
EOF
# Enable Ansible startup playbooks and apply optional LUSTRE_ZONE override
python3 - <<'PYEOF'
from pathlib import Path
import os, re
bp = Path("examples/machine-learning/a4-highgpu-8g/a4high-slurm-blueprint.yaml")
text = bp.read_text().replace("install_ansible: false", "install_ansible: true")
lustre_zone = os.environ.get("LUSTRE_ZONE", "").strip()
zone_line = f"      zone: {lustre_zone}\n" if lustre_zone and lustre_zone != os.environ.get("ZONE", "").strip() else ""
text, n = re.subn(
    r"(  - id: homefs\n.*?    settings:\n)(?:      zone: [^\n]+\n)?",
    lambda m: m.group(1) + zone_line,
    text,
    count=1,
    flags=re.DOTALL,
)
assert n == 1, "Expected homefs settings block not found"
bp.write_text(text)
if zone_line:
    print(f"Configured homefs.settings.zone = {lustre_zone}")
PYEOF
grep -q 'install_ansible: true' examples/machine-learning/a4-highgpu-8g/a4high-slurm-blueprint.yaml
# [END hypercomputer_gpu_train_qwen_megatron_slurm_deployment_configure]

echo "Deploying the A4 Slurm cluster with Managed Lustre (approximately 16 to 20 minutes)..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_cluster_create]
./gcluster deploy \
  -d examples/machine-learning/a4-highgpu-8g/a4high-slurm-deployment.yaml \
  examples/machine-learning/a4-highgpu-8g/a4high-slurm-blueprint.yaml \
  --download-dependencies \
  -w \
  --auto-approve
# [END hypercomputer_gpu_train_qwen_megatron_slurm_cluster_create]

echo "Verifying Slurm login node, Managed Lustre mount, B200 GPUs, and RDMA NICs..."
# [START hypercomputer_gpu_train_qwen_megatron_slurm_cluster_verify]
# Locate the Slurm login node
export LOGIN_NODE="$(gcloud compute instances list \
  --project="${PROJECT_ID:?}" \
  --zones="${ZONE:?}" \
  --filter="labels.ghpc_deployment=${CLUSTER_NAME:?} AND name~login" \
  --format="value(name)" | head -n 1)"
echo "Login node: ${LOGIN_NODE:?}" && \
(
  # Wait for SSH and OS Login readiness over IAP
  for attempt in $(seq 1 12); do
    if gcloud compute ssh "${LOGIN_NODE:?}" \
      --zone="${ZONE:?}" \
      --project="${PROJECT_ID:?}" \
      --tunnel-through-iap \
      --command="true"; then
      break
    fi
    if (( attempt == 12 )); then
      echo "ERROR: Timed out waiting for SSH/OS Login access to ${LOGIN_NODE}." >&2
      exit 1
    fi
    echo "Waiting for SSH/OS Login readiness on ${LOGIN_NODE} (attempt ${attempt}/12)..."
    sleep 15
  done
  gcloud compute ssh "${LOGIN_NODE:?}" \
    --zone="${ZONE:?}" \
    --project="${PROJECT_ID:?}" \
    --tunnel-through-iap \
    --command='set -euo pipefail
# Wait for /home Managed Lustre mount and idle A4 compute nodes
NODE_COUNT='"${NODE_COUNT:?}"'
DEADLINE=$((SECONDS + 1200))
while true; do
  FS_TYPE="$(findmnt -n -T /home -o FSTYPE 2>/dev/null || true)"
  SINFO_OUT="$(sinfo -h -N -p a4high -o "%N %T" 2>/dev/null || true)"
  IDLE_COUNT="$(grep -Ec "[[:space:]]idle$" <<< "${SINFO_OUT}" || true)"
  if [[ "${FS_TYPE,,}" == *lustre* ]] && (( IDLE_COUNT >= NODE_COUNT )); then
    break
  fi
  if (( SECONDS >= DEADLINE )); then
    echo "ERROR: Timed out waiting for /home Managed Lustre and ${NODE_COUNT} idle a4high nodes." >&2
    exit 1
  fi
  STATE_SUMMARY="$(awk "NF {print \$2}" <<< "${SINFO_OUT}" | sort | uniq -c | xargs || true)"
  echo "Waiting (${SECONDS}s elapsed): /home=${FS_TYPE:-unknown}, a4high=${STATE_SUMMARY:-slurmctld starting} (idle# = nodes initializing)..."
  sleep 30
done
# Verify Slurm partition, Lustre OSTs, B200 GPUs, and RDMA NICs
sinfo && echo && df -hT /home && echo && lfs df -h /home && echo
srun --partition=a4high --nodes="${NODE_COUNT}" --ntasks-per-node=1 --gpus-per-node=8 \
  bash -c "echo \"\$(hostname): \$(nvidia-smi --query-gpu=name --format=csv,noheader | sort | uniq -c | xargs) GPUs, \$(ls /sys/class/infiniband | wc -l) RDMA NICs\""'
) || {
  echo "ERROR: Cluster readiness check failed. Fetching recent Slurm controller serial console output (check for 403 compute.instanceTemplates.get IAM errors)..." >&2
  CTRL_NODE="$(gcloud compute instances list --project="${PROJECT_ID:?}" --zones="${ZONE:?}" --filter="labels.ghpc_deployment=${CLUSTER_NAME:?} AND name~controller" --format="value(name)" | head -n 1 || true)"
  [[ -n "${CTRL_NODE}" ]] && gcloud compute instances get-serial-port-output "${CTRL_NODE}" --zone="${ZONE:?}" --project="${PROJECT_ID:?}" | tail -n 80 >&2 || true
  false
}
# [END hypercomputer_gpu_train_qwen_megatron_slurm_cluster_verify]

echo "Success! Slurm cluster ${CLUSTER_NAME} is ready."
