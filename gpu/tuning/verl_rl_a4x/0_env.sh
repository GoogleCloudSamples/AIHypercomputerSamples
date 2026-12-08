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

# [START hypercomputer_gpu_train_ray_verl_a4x_env]
export PROJECT_ID=$(gcloud config get project)
export PROJECT_NUMBER=$(gcloud projects describe ${PROJECT_ID} --format="value(projectNumber)")
export CONTROL_PLANE_REGION="YOUR_REGION"
export NODE_ZONE="YOUR_ZONE"
export CLUSTER_NAME="YOUR_CLUSTER_NAME"
export KSA_NAME="YOUR_KSA_NAME"
export GS_BUCKET="YOUR_GCS_BUCKET"
export NAMESPACE="default"
export GPU_TYPE="YOUR_GPU_TYPE"
export MACHINE_TYPE="YOUR_MACHINE_TYPE"
export RESERVATION="YOUR_RESERVATION_NAME"
export HF_TOKEN="YOUR_HF_TOKEN"

# A4X (GB200 Superchips) only variables
export NUM_GPU_NODES=4
export VERL_IMAGE="verlai/verl:vllm023.aarch64.dev1@sha256:ff7ebaee3eea34f7298044b679e6cbbc01ccfb8c01c38ceb7fb949cc56f53714"
export VERL_REF="v0.9.1"
# [END hypercomputer_gpu_train_ray_verl_a4x_env]

# Timeout for waiting for Ray GPU worker pods to become Ready.
# Used in 4_deploy_workload.sh.
# Default value is 1320s (22 minutes) to account for potential
# GPU node provisioning delays.
export WORKER_TIMEOUT="YOUR_WORKER_TIMEOUT"
