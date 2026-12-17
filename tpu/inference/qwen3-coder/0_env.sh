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

export TPU_TYPE="${TPU_TYPE:-v7x}"

if [[ "${TPU_TYPE}" == "v6e" ]]; then
# [START hypercomputer_tpu_infer_qwen3_coder_env_v6e]
export TPU_TYPE="v6e"
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 40 chars; start with a-z; only a-z, 0-9, -
export PROJECT_ID="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-central1
export ZONE="YOUR_ZONE" # for example, us-central1-b
export RESERVATION="YOUR_RESERVATION_NAME"
export HF_TOKEN="YOUR_HF_TOKEN"
export SGLANG_IMAGE="lmsysorg/sglang:v0.1.0-tpu@sha256:290b7e1078e64bf5e8de9a83ba5cd02193258b9043fcefc2d6d4564b222805ae"
# [END hypercomputer_tpu_infer_qwen3_coder_env_v6e]

elif [[ "${TPU_TYPE}" == "v7x" ]]; then
# [START hypercomputer_tpu_infer_qwen3_coder_env]
export TPU_TYPE="v7x"
export CLUSTER_NAME="YOUR_CLUSTER_NAME" # maximum 40 chars; start with a-z; only a-z, 0-9, -
export PROJECT_ID="YOUR_PROJECT_ID"
export REGION="YOUR_REGION" # for example, us-central1
export ZONE="YOUR_ZONE" # for example, us-central1-c
export RESERVATION="YOUR_RESERVATION_NAME"
export HF_TOKEN="YOUR_HF_TOKEN"
export SGLANG_IMAGE="lmsysorg/sglang:v0.1.0-tpu@sha256:290b7e1078e64bf5e8de9a83ba5cd02193258b9043fcefc2d6d4564b222805ae"
export WORKLOAD_POLICY_NAME="${CLUSTER_NAME}-2x2x2-policy"
# [END hypercomputer_tpu_infer_qwen3_coder_env]

else
  echo "Error: Unsupported TPU_TYPE '${TPU_TYPE}'. Expected 'v6e' or 'v7x'." >&2
  return 1 2>/dev/null || exit 1
fi
