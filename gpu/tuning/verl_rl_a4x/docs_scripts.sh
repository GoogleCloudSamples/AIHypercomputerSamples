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

# [START hypercomputer_gpu_train_ray_verl_a4x_chdir]
cd AIHypercomputerSamples/gpu/tuning/verl_rl_a4x
# [END hypercomputer_gpu_train_ray_verl_a4x_chdir]

# [START hypercomputer_gpu_train_ray_verl_a4x_watch_pods]
kubectl get pods -n "${NAMESPACE}" -w
# [END hypercomputer_gpu_train_ray_verl_a4x_watch_pods]

# [START hypercomputer_gpu_train_ray_verl_a4x_job_logs]
kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- ray job logs "${JOB_ID}" --follow
# [END hypercomputer_gpu_train_ray_verl_a4x_job_logs]

# [START hypercomputer_gpu_train_ray_verl_a4x_verify_checkpoints]
gcloud storage ls "gs://${GS_BUCKET}/verl/checkpoints/"
# [END hypercomputer_gpu_train_ray_verl_a4x_verify_checkpoints]
