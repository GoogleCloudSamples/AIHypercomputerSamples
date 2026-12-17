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

set -euo pipefail

# Preflight verification: confirm HF_TOKEN is valid and reservation exists in region
# [START hypercomputer_gpu_train_ray_verl_auto_preflight]
(
  set -e
  curl -fsS --retry 2 --connect-timeout 10 --max-time 20 \
    -H "Authorization: Bearer ${HF_TOKEN:?Set HF_TOKEN first}" \
    https://huggingface.co/api/whoami-v2 >/dev/null
  if [ -n "${RESERVATION:-}" ]; then
    res_project="${PROJECT_ID:?Set PROJECT_ID first}"
    res_name="${RESERVATION%%/*}"
    if [[ "${RESERVATION}" == projects/*/reservations/* ]]; then
      res_project="$(printf '%s' "${RESERVATION}" | cut -d/ -f2)"
      res_name="$(printf '%s' "${RESERVATION}" | cut -d/ -f4)"
    fi
    matched="$(gcloud compute reservations list \
      --project="${res_project}" \
      --filter="name=${res_name} AND zone~/${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}-[a-z0-9-]+$" \
      --format="value(name)")"
    [ -n "${matched}" ] || { echo "Error: Reservation '${res_name}' not found in ${CONTROL_PLANE_REGION}." >&2; exit 1; }
  fi
  echo "Preflight checks passed."
)
# [END hypercomputer_gpu_train_ray_verl_auto_preflight]

# Create an Autopilot cluster on Rapid channel (required for DRANET in some versions)
# We also enable-ray-operator as in the original script.
# [START hypercomputer_gpu_train_ray_verl_auto_create_cluster]
echo "Creating GKE Autopilot cluster ${CLUSTER_NAME} (this typically takes 5-10 minutes)..."
# To check progress from another terminal:
# gcloud container operations list --filter="targetLink~/${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}"
gcloud container clusters create-auto "${CLUSTER_NAME}" \
    --location="${CONTROL_PLANE_REGION}" \
    --project="${PROJECT_ID}" \
    --release-channel=rapid \
    --enable-ray-operator
# [END hypercomputer_gpu_train_ray_verl_auto_create_cluster]

# Get credentials for your cluster:
# [START hypercomputer_gpu_train_ray_verl_auto_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME:?Set CLUSTER_NAME first}" \
  --location="${CONTROL_PLANE_REGION:?Set CONTROL_PLANE_REGION first}" \
  --project="${PROJECT_ID:?Set PROJECT_ID first}"
# [END hypercomputer_gpu_train_ray_verl_auto_get_creds]

echo "Autopilot cluster ${CLUSTER_NAME} created and credentials configured."
