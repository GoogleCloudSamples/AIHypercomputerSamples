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

# Ensure JobSet and Kueue controllers are ready before workload submission
kubectl wait --for=condition=Established --timeout=300s crd/jobsets.jobset.x-k8s.io
if kubectl -n jobset-system get deployment jobset-controller-manager >/dev/null 2>&1; then
  kubectl wait --for=condition=Available --timeout=300s deployment/jobset-controller-manager -n jobset-system
fi
if kubectl -n kueue-system get deployment kueue-controller-manager >/dev/null 2>&1; then
  kubectl wait --for=condition=Available --timeout=300s deployment/kueue-controller-manager -n kueue-system
fi

echo "[$(date)] ==================== Submitting Model Conversion Workload... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_model]
kubectl delete jobset qwen-hf-to-mt --ignore-not-found
./gcluster job submit \
  --name qwen-hf-to-mt \
  --num-slices 1 \
  --image "${CLOUD_IMAGE_NAME:?}" \
  --compute-type "${COMPUTE_TYPE:?}" \
  --topology "${TOPOLOGY:?}" \
  --gke-custom-templates-path "./gke-templates" \
  --await-job-completion \
  --timeout "2h" \
  --command "[ \"\$JOB_COMPLETION_INDEX\" != \"0\" ] || \
  python3 -m maxtext.checkpoint_conversion.to_maxtext \
  model_name=${MODEL_NAME:?} \
  --hf_model_path='Qwen/Qwen3-30B-A3B-Instruct-2507' \
  base_output_directory=gs://${GCS_BUCKET:?}/${MODEL_NAME}/max-text-format/ \
  scan_layers=True \
  use_multimodal=False \
  skip_jax_distributed_system=true \
  checkpoint_storage_use_zarr3=0 \
  checkpoint_storage_use_ocdbt=0 \
  hardware=cpu \
  --lazy_load_tensors=True"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_model]
echo "[$(date)] ==================== Model converted successfully. ===================="
