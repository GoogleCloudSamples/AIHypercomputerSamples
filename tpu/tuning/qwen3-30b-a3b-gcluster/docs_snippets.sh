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

# [START hypercomputer_tpu_tune_qwen3_30b_rl_authenticate]
gcloud auth login
gcloud auth application-default login
gcloud auth application-default set-quota-project "${PROJECT:?}"

gcloud auth configure-docker gcr.io --quiet
gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet

# Verify your Hugging Face token and access to the Qwen3 model
curl -fsSL -H "Authorization: Bearer ${HF_TOKEN:?}" \
    "https://huggingface.co/api/whoami-v2" >/dev/null
curl -fsSL -H "Authorization: Bearer ${HF_TOKEN:?}" \
    "https://huggingface.co/Qwen/Qwen3-30B-A3B-Instruct-2507/resolve/main/config.json" >/dev/null
# [END hypercomputer_tpu_tune_qwen3_30b_rl_authenticate]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]
cp examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml .
# [END hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]
awk '
  { gsub(/n2-standard-8/, "e2-standard-8"); gsub(/- storage\.objectViewer/, "- storage.admin"); print }
  /system_node_pool_machine_type/ { print "      system_node_pool_zones: [$(vars.zone)]" }
' gke-tpu-v6e-advanced.yaml > gke-tpu-v6e-advanced.yaml.tmp \
    && mv gke-tpu-v6e-advanced.yaml.tmp gke-tpu-v6e-advanced.yaml
# [END hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]
./gcluster deploy gke-tpu-v6e-advanced.yaml \
    --vars project_id="${PROJECT:?}" \
    --vars deployment_name="${CLUSTER_NAME:?}" \
    --vars region="${REGION:?}" \
    --vars zone="${ZONE:?}" \
    --vars num_slices="${CLUSTER_NODEPOOL_COUNT:?}" \
    --vars tpu_topology="${TOPOLOGY:?}" \
    --vars authorized_cidr="0.0.0.0/0" \
    --vars reservation="${RESERVATION:-}" \
    -l IGNORE --auto-approve -w

# Verify that the cluster status is RUNNING
gcloud container clusters describe "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT:?}" \
    --format="value(status)"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]
# Configure gcluster Defaults
./gcluster job config set project "${PROJECT:?}"
./gcluster job config set cluster "${CLUSTER_NAME:?}"
./gcluster job config set location "${REGION:?}"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_model_logs]
# Use the list command to check status
./gcluster job list

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs qwen-hf-to-mt --main-only -f
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_model_logs]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_converted_model]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/max-text-format/"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_converted_model]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_train_logs_v2]
# Use the list command to check status (initially shows "Suspended" briefly while the CPU node pool scales up)
./gcluster job list

# Ensure kubectl credentials are configured
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT:?}"

# Wait for the Pathways head pod to be ready before streaming logs
kubectl wait --for=condition=Ready pod \
    -l jobset.sigs.k8s.io/replicatedjob-name=pathways-head \
    --timeout=600s

# Stream training logs (runs for NUM_BATCHES steps, 50 by default; wait for "Post RL Training: ... mean_reward=..." and job status Succeeded before converting to Hugging Face)
kubectl logs -f \
    -l jobset.sigs.k8s.io/replicatedjob-name=pathways-head \
    -c workload-container
# [END hypercomputer_tpu_tune_qwen3_30b_rl_train_logs_v2]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_training_checkpoints]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/rl/checkpoints/actor/"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_training_checkpoints]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_hf_logs]
# Use the list command to check status
./gcluster job list

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs qwen-mt-to-hf --main-only -f
# The trained model is now available in gs://${GCS_BUCKET}/${MODEL_NAME}/hf-trained/
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_hf_logs]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_hf_weights]
gcloud storage ls -l --readable-sizes "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/hf-trained/"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_hf_weights]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_cleanup_storage_v2]
./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve
gcloud storage rm -r "gs://${GCS_BUCKET:?}"

# Verify that the cluster and bucket are deleted
gcloud container clusters list \
    --project="${PROJECT:?}" \
    --filter="name=${CLUSTER_NAME:?}"
gcloud storage buckets list \
    --project="${PROJECT:?}" \
    --filter="name=${GCS_BUCKET:?}"

# To delete the local deployment folder and copied blueprint
rm -rf .ghpc "${CLUSTER_NAME:?}" gke-tpu-v6e-advanced.yaml
# [END hypercomputer_tpu_tune_qwen3_30b_rl_cleanup_storage_v2]
