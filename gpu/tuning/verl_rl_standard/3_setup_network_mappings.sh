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

echo "Applying network mappings..."
# [START hypercomputer_gpu_train_ray_verl_std_apply_network_mappings]
envsubst '${GVNIC_NETWORK_PREFIX} ${RDMA_NETWORK_PREFIX}' < network-mapping.yaml | kubectl apply -f -
# [END hypercomputer_gpu_train_ray_verl_std_apply_network_mappings]

echo "Network mappings applied."

