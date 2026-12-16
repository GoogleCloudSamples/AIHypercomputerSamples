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

echo "Running preflight checks (CLI tools, APIs, and A4 reservation)..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_preflight]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}

_aihc_preflight() {
  local _err=0
  local _missing_tools=""
  local _tool
  for _tool in gcloud kubectl gke-gcloud-auth-plugin envsubst curl tar python3; do
    if ! command -v "${_tool}" >/dev/null 2>&1; then
      _missing_tools="${_missing_tools:+${_missing_tools}, }${_tool}"
    fi
  done
  if [ -n "${_missing_tools}" ]; then
    printf 'Error: missing required CLI tool(s): %s\n' "${_missing_tools}" >&2
    _err=1
  fi

  local _enabled_apis=""
  if command -v gcloud >/dev/null 2>&1; then
    _enabled_apis="$(gcloud services list --enabled --project="${PROJECT_ID}" --format="value(config.name)" 2>/dev/null || true)"
    if [ -z "${_enabled_apis}" ]; then
      printf 'Error: could not list enabled APIs for project "%s". Verify gcloud authentication and permissions.\n' "${PROJECT_ID}" >&2
      _err=1
    else
      local _api _missing_apis=""
      for _api in \
        container.googleapis.com \
        compute.googleapis.com \
        storage.googleapis.com \
        iam.googleapis.com \
        cloudresourcemanager.googleapis.com \
        serviceusage.googleapis.com \
        logging.googleapis.com \
        monitoring.googleapis.com; do
        if ! printf '%s\n' "${_enabled_apis}" | grep -Fxq "${_api}"; then
          _missing_apis="${_missing_apis:+${_missing_apis}, }${_api}"
        fi
      done
      if [ -n "${_missing_apis}" ]; then
        printf 'Error: required API(s) not enabled in project "%s": %s\n' "${PROJECT_ID}" "${_missing_apis}" >&2
        _err=1
      fi
    fi

    local _res_base="${RESERVATION_NAME%%/*}"
    local _res_err=""
    if ! _res_err="$(gcloud compute reservations describe "${_res_base}" --zone="${ZONE}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      case "${_res_err}" in
        *403*|*PERMISSION_DENIED*|*permission*)
          printf 'Error: missing permission to inspect reservation "%s" in zone "%s" (project "%s"); grant roles/compute.viewer (compute.reservations.get).\n%s\n' "${_res_base}" "${ZONE}" "${PROJECT_ID}" "${_res_err}" >&2
          ;;
        *)
          printf 'Error: reservation "%s" not found in zone "%s" (project "%s").\n%s\n' "${_res_base}" "${ZONE}" "${PROJECT_ID}" "${_res_err}" >&2
          printf '  If using Spot VMs or Flex-start instead of a specific reservation, update examples/gke-a4/gke-a4-deployment.yaml before deploying.\n' >&2
          ;;
      esac
      _err=1
    else
      case "${RESERVATION_NAME}" in
        */reservationBlocks/*)
          local _block_rest="${RESERVATION_NAME#*/reservationBlocks/}"
          local _block_name="${_block_rest%%/*}"
          if ! gcloud compute reservations blocks describe "${_res_base}" \
            --block-name="${_block_name}" --zone="${ZONE}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
            printf 'Error: reservation block "%s" not found in reservation "%s" (zone "%s").\n' \
              "${_block_name}" "${_res_base}" "${ZONE}" >&2
            _err=1
          fi
          ;;
      esac
    fi
  fi

  if [ "${_err}" -ne 0 ]; then
    printf 'Preflight failed. Fix the issue(s) above or see the Troubleshooting section before deploying.\n' >&2
    return 1
  fi
  printf 'Preflight checks passed (CLI tools, required APIs, and reservation verified).\n'
}

_aihc_require_env "qwen-megatron-gke" && _aihc_preflight
# [END hypercomputer_gpu_train_qwen_megatron_gke_preflight]
preflight_rc=$?
[ "${preflight_rc}" -eq 0 ] || exit "${preflight_rc}"

echo "Downloading Cluster Toolkit ${CLUSTER_TOOLKIT_VERSION}..."
if [[ ! -x "cluster-toolkit/gcluster" ]]; then
# [START hypercomputer_gpu_train_qwen_megatron_gke_toolkit_download]
_aihc_download_toolkit() {
  local _bundle="" _expected_sha256="" _actual_sha256=""
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)
      _bundle="gcluster_bundle_linux_amd64.tgz"
      _expected_sha256="98632077b6843c84b8f6001ff08ec01023556ff2409bc56c9e0cad944a279beb"
      ;;
    Linux-aarch64|Linux-arm64)
      _bundle="gcluster_bundle_linux_arm64.tgz"
      _expected_sha256="9ef0d4e7dece4c91a95adbabe0b6451950bce1e9b170391fee2daf2c4e73d8b6"
      ;;
    Darwin-x86_64)
      _bundle="gcluster_bundle_mac_amd64.tgz"
      _expected_sha256="8374f417fe8016e8a07b04f3cc6e09ad4df3bc6534abb9e062221898f1ebb477"
      ;;
    Darwin-arm64)
      _bundle="gcluster_bundle_mac_arm64.tgz"
      _expected_sha256="a82a3e887f3909d4cf2ed17d5edf1f4ab8a69ac2f12e8b9717cd68c78a092992"
      ;;
    *)
      printf 'Error: unsupported platform: %s-%s\n' "$(uname -s)" "$(uname -m)" >&2
      return 1
      ;;
  esac
  if [ "${CLUSTER_TOOLKIT_VERSION}" != "v1.109.0" ]; then
    _expected_sha256="${CLUSTER_TOOLKIT_SHA256:-}"
    if [ -z "${_expected_sha256}" ]; then
      printf 'Error: CLUSTER_TOOLKIT_VERSION is %s; export CLUSTER_TOOLKIT_SHA256 from the GitHub release before downloading.\n' \
        "${CLUSTER_TOOLKIT_VERSION}" >&2
      return 1
    fi
  fi
  curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${CLUSTER_TOOLKIT_VERSION}/${_bundle}" \
    -o "${_bundle}" || return 1
  if command -v sha256sum >/dev/null 2>&1; then
    _actual_sha256="$(sha256sum "${_bundle}" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    _actual_sha256="$(shasum -a 256 "${_bundle}" | awk '{print $1}')"
  else
    printf 'Error: sha256sum or shasum is required to verify %s.\n' "${_bundle}" >&2
    rm -f "${_bundle}"
    return 1
  fi
  if [ "${_actual_sha256}" != "${_expected_sha256}" ]; then
    printf 'Error: SHA256 mismatch for %s (expected %s, got %s).\n' \
      "${_bundle}" "${_expected_sha256}" "${_actual_sha256}" >&2
    rm -f "${_bundle}"
    return 1
  fi
  mkdir -p cluster-toolkit && tar -xzf "${_bundle}" -C cluster-toolkit && rm -f "${_bundle}"
}

_aihc_require_env "qwen-megatron-gke" && _aihc_download_toolkit && cd cluster-toolkit && ./gcluster --version
# [END hypercomputer_gpu_train_qwen_megatron_gke_toolkit_download]
dl_rc=$?
[ "${dl_rc}" -eq 0 ] || exit "${dl_rc}"
else
  echo "Cluster Toolkit already downloaded in ./cluster-toolkit."
  cd cluster-toolkit
  ./gcluster --version
fi

echo "Creating the Cloud Storage bucket for the Terraform state..."
if gcloud storage buckets describe "gs://${BUCKET_NAME}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Bucket gs://${BUCKET_NAME} already exists. Ensuring versioning is enabled..."
  gcloud storage buckets update "gs://${BUCKET_NAME}" --versioning
else
# [START hypercomputer_gpu_train_qwen_megatron_gke_tf_bucket_create]
_aihc_require_env "qwen-megatron-gke" && \
  gcloud storage buckets create "gs://${BUCKET_NAME}" \
    --project="${PROJECT_ID}" \
    --location="${REGION}" \
    --default-storage-class=STANDARD \
    --uniform-bucket-level-access && \
  gcloud storage buckets update "gs://${BUCKET_NAME}" --versioning
# [END hypercomputer_gpu_train_qwen_megatron_gke_tf_bucket_create]
bucket_rc=$?
[ "${bucket_rc}" -eq 0 ] || exit "${bucket_rc}"
fi

echo "Configuring the Cluster Toolkit deployment file..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_deployment_configure]
_aihc_require_env "qwen-megatron-gke" && cat <<EOF > examples/gke-a4/gke-a4-deployment.yaml
terraform_backend_defaults:
  type: gcs
  configuration:
    bucket: ${BUCKET_NAME}
vars:
  project_id: ${PROJECT_ID}
  deployment_name: ${CLUSTER_NAME}
  region: ${REGION}
  zone: ${ZONE}
  static_node_count: ${NODE_COUNT}
  authorized_cidr: "${AUTHORIZED_CIDR}"
  reservation_affinity:
    consume_reservation_type: SPECIFIC_RESERVATION
    specific_reservations:
    - name: ${RESERVATION_NAME}
EOF
# [END hypercomputer_gpu_train_qwen_megatron_gke_deployment_configure]
cfg_rc=$?
[ "${cfg_rc}" -eq 0 ] || exit "${cfg_rc}"

echo "Deploying the A4 GKE cluster (this takes ~18-20 minutes)..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_cluster_create]
_aihc_require_env "qwen-megatron-gke" && \
  ./gcluster deploy \
    --download-dependencies \
    -d examples/gke-a4/gke-a4-deployment.yaml \
    examples/gke-a4/gke-a4.yaml \
    --auto-approve -w
# [END hypercomputer_gpu_train_qwen_megatron_gke_cluster_create]
deploy_rc=$?
[ "${deploy_rc}" -eq 0 ] || exit "${deploy_rc}"

echo "Fetching cluster credentials and verifying cluster readiness..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_cluster_get_creds]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}

_aihc_wait_addons() {
  printf 'Waiting for gIB NCCL installer, RDMA ResourceClaimTemplate, Kueue queues, and Cloud Storage FUSE PVCs...\n'
  local _limit=60 _count=0 _train_pvc="" _ckpt_pvc=""
  while true; do
    _train_pvc="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].metadata.name}' 2>/dev/null || true)"
    _ckpt_pvc="$(kubectl get pvc -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].metadata.name}' 2>/dev/null || true)"
    if kubectl get daemonset/nccl-rdma-installer -n kube-system >/dev/null 2>&1 && \
       kubectl get resourceclaimtemplate default-rdma >/dev/null 2>&1 && \
       kubectl get localqueue a4 >/dev/null 2>&1 && \
       [ -n "${_train_pvc}" ] && [ -n "${_ckpt_pvc}" ]; then
      break
    fi
    if [ "${_count}" -ge "${_limit}" ]; then
      printf 'Error: timed out waiting for cluster add-ons and PVCs. See the Troubleshooting section.\n' >&2
      kubectl get daemonset -n kube-system >&2 || true
      kubectl get resourceclaimtemplate,clusterqueue,localqueue,pvc >&2 || true
      return 1
    fi
    sleep 5
    _count=$((_count + 1))
  done
  kubectl rollout status daemonset/nccl-rdma-installer -n kube-system --timeout=900s || {
    printf 'Error: nccl-rdma-installer DaemonSet failed to roll out. See the Troubleshooting section.\n' >&2
    return 1
  }
  kubectl -n jobset-system wait --for=condition=Available deployment --all --timeout=300s || {
    printf 'Error: jobset-system deployments did not become Available. See the Troubleshooting section.\n' >&2
    return 1
  }
  kubectl -n kueue-system wait --for=condition=Available deployment --all --timeout=300s || {
    printf 'Error: kueue-system deployments did not become Available. See the Troubleshooting section.\n' >&2
    return 1
  }
}

_aihc_require_env "qwen-megatron-gke" && \
  gcloud container clusters get-credentials "${CLUSTER_NAME}" \
    --region="${REGION}" \
    --project="${PROJECT_ID}" && \
  _aihc_wait_addons && {
    kubectl get nodes -l cloud.google.com/gke-nodepool=a4-highgpu-8g-a4-pool -o wide
    kubectl get daemonset nccl-rdma-installer -n kube-system
    kubectl get resourceclaimtemplate default-rdma
    kubectl get clusterqueue,localqueue
    kubectl get pvc
  }
# [END hypercomputer_gpu_train_qwen_megatron_gke_cluster_get_creds]
creds_rc=$?
[ "${creds_rc}" -eq 0 ] || exit "${creds_rc}"

echo "Success! Cluster ${CLUSTER_NAME} is ready."
