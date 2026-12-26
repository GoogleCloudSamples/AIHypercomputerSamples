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

# Define pinned CI tool versions and checksums
terraform_version="1.12.2"
terraform_sha256="1eaed12ca41fcfe094da3d76a7e9aa0639ad3409c43be0103ee9f5a1ff4b7437"
helm_version="v3.22.2"
helm_sha256="ceb5ab7ba9f8e973a79c23fe68b5932dbf4f943cb2de0679aaf54e68794a9ffd"
install_temp_dir="/tmp/bin_dependencies"
mkdir -p "${install_temp_dir}"

# Install Terraform
if ! command -v terraform >/dev/null 2>&1; then
  echo "[$(date)] Installing Terraform..."
  curl -f -s -L \
    -o "${install_temp_dir}/terraform.zip" \
    "https://releases.hashicorp.com/terraform/${terraform_version}/terraform_${terraform_version}_linux_amd64.zip"
  printf '%s  %s\n' "${terraform_sha256}" "${install_temp_dir}/terraform.zip" | sha256sum -c -
  python3 -m zipfile -e "${install_temp_dir}/terraform.zip" "${install_temp_dir}"
  sudo mv "${install_temp_dir}/terraform" /usr/local/bin/
  sudo chmod +x /usr/local/bin/terraform
  rm -f "${install_temp_dir}/terraform.zip"
fi

# Install Helm
if ! command -v helm >/dev/null 2>&1; then
  echo "[$(date)] Installing Helm ${helm_version}..."
  curl -fsSL \
    -o "${install_temp_dir}/helm.tar.gz" \
    "https://get.helm.sh/helm-${helm_version}-linux-amd64.tar.gz"
  printf '%s  %s\n' "${helm_sha256}" "${install_temp_dir}/helm.tar.gz" | sha256sum -c -
  tar -xzf "${install_temp_dir}/helm.tar.gz" -C "${install_temp_dir}" linux-amd64/helm
  sudo mv "${install_temp_dir}/linux-amd64/helm" /usr/local/bin/helm
  sudo chmod +x /usr/local/bin/helm
  rm -f "${install_temp_dir}/helm.tar.gz"
  rmdir "${install_temp_dir}/linux-amd64" 2>/dev/null || true
fi

echo "[$(date)] ==================== Verifying required variables, token, and reservation... ===================="
: "${PROJECT_ID:?}" "${REGION:?}" "${ZONE:?}" "${CLUSTER_NAME:?}" "${GCS_BUCKET:?}" "${HF_TOKEN:?}"
if [ "${HF_TOKEN}" = "YOUR_HF_TOKEN" ]; then
  echo "Error: replace YOUR_HF_TOKEN with your Hugging Face access token." >&2
  exit 1
fi
# [START hypercomputer_gpu_infer_qwen38_2t_preflight]
curl -fsSL --retry 3 -H "Authorization: Bearer ${HF_TOKEN:?}" "https://huggingface.co/api/whoami-v2" >/dev/null
if [ "${USE_FLEX_START:-false}" != "true" ] && [ "${USE_SPOT:-false}" != "true" ] && \
   [ -n "${RESERVATION_NAME:-}" ] && [[ "${RESERVATION_NAME}" != YOUR_* && "${RESERVATION_NAME}" != "none" && "${RESERVATION_NAME}" != */* ]]; then
  gcloud compute reservations describe "${RESERVATION_NAME}" --zone="${ZONE:?}" --project="${PROJECT_ID:?}" >/dev/null
fi
# [END hypercomputer_gpu_infer_qwen38_2t_preflight]

echo "[$(date)] ==================== Installing Cluster Toolkit... ===================="
if [[ ! -x "cluster-toolkit/gcluster" ]]; then
  # [START hypercomputer_gpu_infer_qwen38_2t_install_cluster_toolkit]
  TAG="${CLUSTER_TOOLKIT_VERSION:-v1.104.0}"
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)              BUNDLE="gcluster_bundle_linux_amd64.tgz" ;;
    Linux-aarch64|Linux-arm64) BUNDLE="gcluster_bundle_linux_arm64.tgz" ;;
    Darwin-x86_64)             BUNDLE="gcluster_bundle_mac_amd64.tgz" ;;
    Darwin-arm64)              BUNDLE="gcluster_bundle_mac_arm64.tgz" ;;
    *) BUNDLE=""; echo "Unsupported platform: $(uname -s)-$(uname -m)" >&2 ;;
  esac
  mkdir -p cluster-toolkit
  curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${TAG}/${BUNDLE:?}" | tar -xz -C cluster-toolkit
  ./cluster-toolkit/gcluster --version
  # [END hypercomputer_gpu_infer_qwen38_2t_install_cluster_toolkit]
else
  echo "Cluster Toolkit already downloaded in ./cluster-toolkit."
  ./cluster-toolkit/gcluster --version
fi

echo "[$(date)] ==================== Creating Terraform state GCS bucket... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_create_tf_bucket]
if ! gcloud storage buckets describe "gs://${GCS_BUCKET:?}" --project="${PROJECT_ID:?}" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://${GCS_BUCKET}" \
      --default-storage-class=STANDARD \
      --project="${PROJECT_ID}" \
      --location="${REGION:?}" \
      --uniform-bucket-level-access && \
  gcloud storage buckets update "gs://${GCS_BUCKET}" --versioning
# [START_EXCLUDE silent]
else
  gcloud storage buckets update "gs://${GCS_BUCKET}" --versioning
# [END_EXCLUDE]
fi
# [END hypercomputer_gpu_infer_qwen38_2t_create_tf_bucket]
[ "$?" -eq 0 ] || exit 1

echo "[$(date)] ==================== Configuring gke-a4 deployment blueprint... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_configure_blueprint]
cat <<EOF > cluster-toolkit/gke-a4-deployment.yaml
terraform_backend_defaults:
  type: gcs
  configuration:
    bucket: ${GCS_BUCKET:?}

vars:
  project_id: ${PROJECT_ID:?}
  deployment_name: ${CLUSTER_NAME:?}
  region: ${REGION:?}
  zone: ${ZONE:?}
  static_node_count: 4
  authorized_cidr: "${AUTHORIZED_CIDR:-0.0.0.0/0}"
  reservation_affinity:
    consume_reservation_type: SPECIFIC_RESERVATION
    specific_reservations:
    - name: ${RESERVATION_NAME:?}
EOF
# [END hypercomputer_gpu_infer_qwen38_2t_configure_blueprint]

echo "[$(date)] ==================== Deploying GKE A4 cluster ${CLUSTER_NAME} with Cluster Toolkit... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_cluster_create]
(
  cd cluster-toolkit && ./gcluster deploy \
      --download-dependencies \
      -d gke-a4-deployment.yaml \
      examples/gke-a4/gke-a4.yaml \
      --auto-approve -w
)
# [END hypercomputer_gpu_infer_qwen38_2t_cluster_create]

echo "[$(date)] ==================== Getting cluster credentials... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_cluster_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT_ID:?}"
# [END hypercomputer_gpu_infer_qwen38_2t_cluster_get_creds]

echo "[$(date)] ==================== Creating hf-secret secret... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_secret_create]
kubectl create secret generic hf-secret \
    --from-literal=hf_api_token="${HF_TOKEN:?}" \
    --dry-run=client -o yaml | kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -
# [END hypercomputer_gpu_infer_qwen38_2t_secret_create]

echo "[$(date)] ==================== Installing KAI Scheduler and Dynamo Platform... ===================="
# [START hypercomputer_gpu_infer_qwen38_2t_install_dynamo]
RELEASE_VERSION="${DYNAMO_RELEASE_VERSION:-1.5.0}"
helm pull "https://helm.ngc.nvidia.com/nvidia/ai-dynamo/charts/dynamo-platform-${RELEASE_VERSION}.tgz"
tar -zxf "dynamo-platform-${RELEASE_VERSION}.tgz"

helm upgrade --install kai-scheduler ./dynamo-platform/charts/kai-scheduler \
    --set scheduler.args.default-staleness-grace-period="-1s" \
    --set topologyMigration.enabled=false

kubectl wait --for=condition=Available deployment/kai-operator --timeout=120s
for _i in $(seq 1 60); do
  kubectl get deployment/queue-controller >/dev/null 2>&1 && break
  sleep 2
done
kubectl wait --for=condition=Available deployment/queue-controller --timeout=120s

helm upgrade --install dynamo-platform ./dynamo-platform \
    --set global.grove.install=true \
    --set global.grove.enabled=true \
    --set global.kai-scheduler.enabled=true

kubectl wait --for=condition=Available deployment/dynamo-platform-dynamo-operator-controller-manager --timeout=300s
kubectl wait --for=condition=Available deployment/grove-operator --timeout=300s
# [END hypercomputer_gpu_infer_qwen38_2t_install_dynamo]

echo "[$(date)] ==================== Cluster and Dynamo setup completed! ===================="
