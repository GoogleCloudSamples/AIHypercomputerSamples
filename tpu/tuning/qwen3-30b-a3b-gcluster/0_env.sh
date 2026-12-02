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

# [START hypercomputer_tpu_tune_qwen3_30b_rl_env_v2]
export PROJECT="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-east5
export ZONE="YOUR_ZONE" # for example, us-east5-a
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 20 chars; start with a-z; only a-z, 0-9, -
export GCS_BUCKET="YOUR_BUCKET_NAME" # globally unique Cloud Storage bucket name
export CLOUD_IMAGE_NAME="us-docker.pkg.dev/cloud-tpu-images/maxtext-images/tpu_post_training:0.2.4"
export COMPUTE_TYPE="ct6e-standard-4t"
export TOPOLOGY="4x8"
export CLUSTER_NODEPOOL_COUNT=1
export RESERVATION="YOUR_RESERVATION_NAME" # pre-existing v6e-32 TPU reservation name
export MODEL_NAME="qwen3-30b-a3b"
export NUM_BATCHES=50
export CLUSTER_TOOLKIT_VERSION="v1.103.0"
export HF_TOKEN="YOUR_HF_TOKEN"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_env_v2]

# Ensure CLUSTER_NAME is <= 20 chars so service account IDs (${CLUSTER_NAME}-gke-np-sa) stay <= 30 chars
case "$CLUSTER_NAME" in
  pkb-*-cluster)
    export CLUSTER_NAME="${CLUSTER_NAME%-cluster}"
    ;;
esac
if [ "${#CLUSTER_NAME}" -gt 20 ]; then
  export CLUSTER_NAME="$(printf '%.20s' "$CLUSTER_NAME")"
fi
