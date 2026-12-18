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

# [START hypercomputer_tpu_train_qwen3_30b_a3b_authenticate]
gcloud auth login
gcloud auth application-default login
# [END hypercomputer_tpu_train_qwen3_30b_a3b_authenticate]

# [START hypercomputer_tpu_train_qwen3_30b_a3b_install_cluster_toolkit]
OS=$(uname -s | tr '[:upper:]' '[:lower:]')
case "${OS}" in
  darwin) OS="mac" ;;
esac
ARCH=$(uname -m)
case "${ARCH}" in
  x86_64) ARCH="amd64" ;;
  arm64|aarch64) ARCH="arm64" ;;
esac
mkdir -p ~/cluster-toolkit
curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/v${CTK_VERSION:?}/gcluster_bundle_${OS}_${ARCH}.tgz" \
  | tar -xz -C ~/cluster-toolkit
cd ~/cluster-toolkit && ./gcluster --version
# [END hypercomputer_tpu_train_qwen3_30b_a3b_install_cluster_toolkit]

# [START hypercomputer_tpu_train_qwen3_30b_a3b_clone_torchtitan_home]
cd ~
git clone --depth 1 --branch torch-tpu-v0.2.0 https://github.com/google-pytorch/torchtitan.git
cd torchtitan
# [END hypercomputer_tpu_train_qwen3_30b_a3b_clone_torchtitan_home]

# [START hypercomputer_tpu_train_qwen3_30b_a3b_cd_cluster_toolkit]
cd ~/cluster-toolkit
# [END hypercomputer_tpu_train_qwen3_30b_a3b_cd_cluster_toolkit]

# [START hypercomputer_tpu_train_qwen3_30b_a3b_watch_job]
cd ~/cluster-toolkit
# Check the job status
./gcluster job list --cluster "${CLUSTER_NAME:?}" --project "${PROJECT_ID:?}" --location "${REGION:?}"
# Stream logs from the rank-0 Pod only
./gcluster job logs "${WORKLOAD_NAME:?}" --cluster "${CLUSTER_NAME:?}" --project "${PROJECT_ID:?}" --location "${REGION:?}" --main-only -f
# [END hypercomputer_tpu_train_qwen3_30b_a3b_watch_job]

# [START hypercomputer_tpu_train_qwen3_30b_a3b_destroy_cluster_home]
cd ~/cluster-toolkit
./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve --download-dependencies
# [END hypercomputer_tpu_train_qwen3_30b_a3b_destroy_cluster_home]

# [START hypercomputer_tpu_train_qwen3_30b_a3b_delete_resources]
gcloud storage rm -r "gs://${BUCKET_NAME:?}" "gs://${TF_STATE_BUCKET:?}"
gcloud artifacts repositories delete "${AR_REPO:?}" --location "${REGION:?}" --project "${PROJECT_ID:?}" --quiet
# [END hypercomputer_tpu_train_qwen3_30b_a3b_delete_resources]
