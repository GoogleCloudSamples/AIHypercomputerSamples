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

# [START hypercomputer_tpu_tune_gemma3_sft_ssh]
gcloud compute ssh "${NAME}" --zone "${ZONE}" --project "${PROJECT}"
# [END hypercomputer_tpu_tune_gemma3_sft_ssh]

# [START hypercomputer_tpu_tune_gemma3_sft_verify_cleanup]
gcloud compute instances list --project="${PROJECT}" --filter="name=${NAME}"
# [END hypercomputer_tpu_tune_gemma3_sft_verify_cleanup]

# [START hypercomputer_tpu_tune_gemma3_sft_list_tensorboard]
ls -lh "${BASE_OUTPUT_DIRECTORY:?}/${RUN_NAME:?}/tensorboard"
# [END hypercomputer_tpu_tune_gemma3_sft_list_tensorboard]

# [START hypercomputer_tpu_tune_gemma3_sft_launch_tensorboard]
uv venv --python 3.12 /tmp/tb-venv && \
  uv pip install --python /tmp/tb-venv/bin/python tensorboard && \
  /tmp/tb-venv/bin/tensorboard --logdir "${BASE_OUTPUT_DIRECTORY:?}/${RUN_NAME:?}/tensorboard" --port 8080
# [END hypercomputer_tpu_tune_gemma3_sft_launch_tensorboard]

# [START hypercomputer_tpu_tune_gemma3_sft_tensorboard_port_forward]
gcloud compute ssh "${NAME:?}" --zone="${ZONE:?}" --project="${PROJECT:?}" -- -L 8080:localhost:8080
# [END hypercomputer_tpu_tune_gemma3_sft_tensorboard_port_forward]
