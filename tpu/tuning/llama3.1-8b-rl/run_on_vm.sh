#!/bin/bash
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

# [START hypercomputer_tpu_tune_llama_rl_maxtext_0]
sudo apt update && sudo apt upgrade -y --fix-missing
# [END hypercomputer_tpu_tune_llama_rl_maxtext_0]

# [START hypercomputer_tpu_tune_llama_rl_maxtext_1]
sudo apt install -y build-essential cmake ninja-build
# [END hypercomputer_tpu_tune_llama_rl_maxtext_1]

# [START hypercomputer_tpu_tune_llama_rl_maxtext_2]
curl -LsSf https://astral.sh/uv/install.sh | sh
source "${HOME}/.local/bin/env"
# [END hypercomputer_tpu_tune_llama_rl_maxtext_2]

# [START hypercomputer_tpu_tune_llama_rl_maxtext_3]
uv python install 3.12
uv venv --python 3.12 --seed maxtext_venv
source maxtext_venv/bin/activate
# [END hypercomputer_tpu_tune_llama_rl_maxtext_3]

# [START hypercomputer_tpu_tune_llama_rl_maxtext_4]
UV_TORCH_BACKEND=cpu uv pip install "maxtext[tpu-post-train]==0.2.3" --resolution=lowest
# [END hypercomputer_tpu_tune_llama_rl_maxtext_4]

# [START hypercomputer_tpu_tune_llama_rl_maxtext_5]
install_tpu_post_train_extra_deps
# [END hypercomputer_tpu_tune_llama_rl_maxtext_5]

# [START hypercomputer_tpu_tune_llama_rl_tune_0_env]
export HF_TOKEN="YOUR_HF_TOKEN"
export MODEL_NAME='llama3.1-8b-Instruct'
export MODEL_CHECKPOINT_DIRECTORY=/dev/shm/$MODEL_NAME/mt-format/
export USE_PATHWAYS=0 # Set to 1 for Pathways, 0 for McJAX
export LAZY_LOAD_TENSORS=False # True to use lazy load, False to use eager load.
# [END hypercomputer_tpu_tune_llama_rl_tune_0_env]
export HF_TOKEN=$YOUR_HF_TOKEN

# [START hypercomputer_tpu_tune_llama_rl_tune_1_convert]
python3 -m maxtext.checkpoint_conversion.to_maxtext \
    model_name="${MODEL_NAME?}" \
    base_output_directory="${MODEL_CHECKPOINT_DIRECTORY?}" \
    scan_layers=True \
    use_multimodal=False \
    hardware=cpu \
    skip_jax_distributed_system=true \
    checkpoint_storage_use_zarr3=$((1 - USE_PATHWAYS)) \
    checkpoint_storage_use_ocdbt=$((1 - USE_PATHWAYS)) \
    --lazy_load_tensors="${LAZY_LOAD_TENSORS?}"
# [END hypercomputer_tpu_tune_llama_rl_tune_1_convert]

# [START hypercomputer_tpu_tune_llama_rl_tune_2_env]
# -- MaxText configuration --
export BASE_OUTPUT_DIRECTORY=/dev/shm/$MODEL_NAME/post-train/
RUN_NAME=$(date +%Y-%m-%d-%H-%M-%S)
export RUN_NAME
export CHIPS_PER_VM=8
export NUM_BATCHES=50
export MAXTEXT_CKPT_PATH=$MODEL_CHECKPOINT_DIRECTORY/0/items
# -- Single-host TPU runtime configuration (consumed by JAX/libtpu) --
# Bypass Compute Engine metadata server discovery for local v6e-8 execution.
export TPU_ACCELERATOR_TYPE=v6e-8
export TPU_WORKER_ID=0
TPU_NAME=$(hostname)
export TPU_NAME
export TPU_SKIP_MDS_QUERY=1
export TPU_WORKER_HOSTNAMES=localhost
export TPU_TOPOLOGY=2x4
export TPU_CHIPS_PER_HOST_BOUNDS=2,4,1
export TPU_HOST_BOUNDS=1,1,1
# [END hypercomputer_tpu_tune_llama_rl_tune_2_env]

# [START hypercomputer_tpu_tune_llama_rl_tune_3_run]
python3 -m maxtext.trainers.post_train.rl.train_rl \
    model_name="${MODEL_NAME?}" \
    load_parameters_path="${MAXTEXT_CKPT_PATH?}" \
    run_name="${RUN_NAME?}" \
    base_output_directory="${BASE_OUTPUT_DIRECTORY?}" \
    chips_per_vm="${CHIPS_PER_VM?}" \
    num_batches="${NUM_BATCHES?}" \
    num_test_batches=10 \
    rollout_data_parallelism=1 \
    rollout_tensor_parallelism=-1
# [END hypercomputer_tpu_tune_llama_rl_tune_3_run]

# [START hypercomputer_tpu_tune_llama_rl_tune_4_env]
export HF_EXPORT=/dev/shm/$MODEL_NAME/hf-trained/
export HF_MODEL_NAME=llama3.1-8b-Instruct
export POST_TRAIN_PATH=$BASE_OUTPUT_DIRECTORY/$RUN_NAME/checkpoints/actor/$NUM_BATCHES/model_params
# [END hypercomputer_tpu_tune_llama_rl_tune_4_env]

# [START hypercomputer_tpu_tune_llama_rl_tune_5_convert]
python3 -m maxtext.checkpoint_conversion.to_huggingface \
    model_name="${HF_MODEL_NAME?}" \
    load_parameters_path="${POST_TRAIN_PATH?}" \
    base_output_directory="${HF_EXPORT?}" \
    scan_layers=True \
    use_multimodal=False \
    weight_dtype=bfloat16
# [END hypercomputer_tpu_tune_llama_rl_tune_5_convert]

# [START hypercomputer_tpu_tune_llama_rl_verify_export]
ls -lh "${HF_EXPORT}"
# [END hypercomputer_tpu_tune_llama_rl_verify_export]
