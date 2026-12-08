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

echo "Cloning verl (${VERL_REF}) and preprocessing GSM8K dataset..."
# [START hypercomputer_gpu_train_ray_verl_a4x_prep_gsm8k]
git clone --depth 1 --branch "${VERL_REF}" https://github.com/verl-project/verl.git

VENV_DIR=.venv
python3 -m venv "${VENV_DIR}"
source "${VENV_DIR}/bin/activate"
pip install --upgrade pip
pip install ./verl

python3 verl/examples/data_preprocess/gsm8k.py --local_save_dir ~/data/gsm8k
# [END hypercomputer_gpu_train_ray_verl_a4x_prep_gsm8k]

echo "Downloading Qwen/Qwen3.8-27B model weights..."
# [START hypercomputer_gpu_train_ray_verl_a4x_download_model]
hf download Qwen/Qwen3.8-27B \
  --revision 37561816e66b5b9153b1b64c10968c18c1e6f4a0 \
  --local-dir Qwen3.8-27B
# [END hypercomputer_gpu_train_ray_verl_a4x_download_model]

echo "Uploading verl, Qwen3.8-27B, and GSM8K dataset to gs://${GS_BUCKET}/..."
# [START hypercomputer_gpu_train_ray_verl_a4x_upload_data]
gcloud storage cp --recursive verl "gs://${GS_BUCKET}/verl"
gcloud storage cp --recursive Qwen3.8-27B "gs://${GS_BUCKET}/Qwen3.8-27B"
gcloud storage cp --recursive ~/data/gsm8k/* "gs://${GS_BUCKET}/gsm8k/"
# [END hypercomputer_gpu_train_ray_verl_a4x_upload_data]

echo "Model and data preparation complete."
