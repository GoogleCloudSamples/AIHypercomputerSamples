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

# This file contains the exact documentation snippets for checking logs,
# containing placeholders like <pod suffix> that shouldn't be executed in CI.

# [START hypercomputer_tpu_tune_gemma4_26b_rl_authenticate]
gcloud auth login
gcloud auth application-default login --no-launch-browser
gcloud auth application-default set-quota-project "${PROJECT:?}"

gcloud auth configure-docker gcr.io --quiet
gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet

# Verify your Hugging Face token and access to the Gemma 4 model
curl -fsSL -H "Authorization: Bearer ${HF_TOKEN:?}" \
    "https://huggingface.co/api/whoami-v2" >/dev/null
curl -fsSL -H "Authorization: Bearer ${HF_TOKEN:?}" \
    "https://huggingface.co/google/gemma-4-26b-a4b-it/resolve/main/config.json" >/dev/null
# [END hypercomputer_tpu_tune_gemma4_26b_rl_authenticate]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_create_cluster]
TMP_DIR=$(mktemp -d)
BLUEPRINT_FILE="${TMP_DIR}/gke-tpu-v6e-advanced.yaml"

# Switch the system node pool to e2-standard-8 pinned to ZONE and grant
# storage.admin to the node pool service account for checkpoint writes
awk '
  { gsub(/n2-standard-8/, "e2-standard-8"); gsub(/- storage\.objectViewer/, "- storage.admin"); print }
  /system_node_pool_machine_type/ { print "      system_node_pool_zones: [$(vars.zone)]" }
' ./examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml > "${BLUEPRINT_FILE}"

./gcluster deploy "${BLUEPRINT_FILE}" \
    --vars "project_id=${PROJECT:?},deployment_name=${CLUSTER_NAME:?},region=${REGION:?},zone=${ZONE:?},num_slices=${CLUSTER_NODEPOOL_COUNT:?},tpu_topology=${TOPOLOGY:?},authorized_cidr=0.0.0.0/0,reservation=${RESERVATION:-}" \
    -l IGNORE --auto-approve -w

# Verify that the cluster status is RUNNING
gcloud container clusters describe "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT:?}" \
    --format="value(status)"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_create_cluster]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_configure_defaults]
# Configure gcluster Defaults
./gcluster job config set project "${PROJECT:?}"
./gcluster job config set cluster "${CLUSTER_NAME:?}"
./gcluster job config set location "${REGION:?}"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_configure_defaults]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_convert_model_logs]
# Use the list command to check status
./gcluster job list

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs gemma4-hf-to-mt --main-only -f
# [END hypercomputer_tpu_tune_gemma4_26b_rl_convert_model_logs]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_verify_converted_model]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/max-text-format/"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_verify_converted_model]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_train_logs_v2]
# Use the list command to check status (initially shows "Suspended" briefly while the CPU node pool scales up)
./gcluster job list

# Ensure kubectl is configured
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
  --location="${REGION:?}" \
  --project="${PROJECT:?}"

# Wait for the Pathways head pod to be ready before streaming logs
kubectl wait --for=condition=Ready pod \
    -l job-name=gemma4-training-pathways-head-0 \
    --timeout=600s

# Stream training logs (runs for NUM_BATCHES steps, 50 by default; wait for "Post RL Training: ... mean_reward=..." and job status Succeeded before converting to Hugging Face)
kubectl logs -f \
    -l job-name=gemma4-training-pathways-head-0 \
    -c workload-container
# [END hypercomputer_tpu_tune_gemma4_26b_rl_train_logs_v2]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_verify_training_checkpoints]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/rl/checkpoints/actor/"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_verify_training_checkpoints]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_convert_hf_logs]
# Use the list command to check status
./gcluster job list 

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs gemma4-mt-to-hf --main-only -f

# The trained model is now available in gs://${GCS_BUCKET}/${MODEL_NAME}/hf-trained/
# [END hypercomputer_tpu_tune_gemma4_26b_rl_convert_hf_logs]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_verify_hf_weights]
gcloud storage ls -l --readable-sizes "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/hf-trained/"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_verify_hf_weights]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_cleanup_storage_v2]
./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve
gcloud storage rm -r "gs://${GCS_BUCKET:?}"

# Verify that the cluster and bucket are deleted
gcloud container clusters list \
    --project="${PROJECT:?}" \
    --filter="name=${CLUSTER_NAME:?}"
gcloud storage buckets list \
    --project="${PROJECT:?}" \
    --filter="name=${GCS_BUCKET:?}"

# To delete the local deployment folder
rm -rf .ghpc "${CLUSTER_NAME:?}"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_cleanup_storage_v2]
