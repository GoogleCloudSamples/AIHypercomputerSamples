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

# [START hypercomputer_tpu_train_muse_glimmer_30b_authenticate]
gcloud auth login
gcloud auth application-default login
# [END hypercomputer_tpu_train_muse_glimmer_30b_authenticate]

# [START hypercomputer_tpu_train_muse_glimmer_30b_auth_login]
gcloud auth login
# [END hypercomputer_tpu_train_muse_glimmer_30b_auth_login]

# [START hypercomputer_tpu_train_muse_glimmer_30b_auth_adc]
gcloud auth application-default login
# [END hypercomputer_tpu_train_muse_glimmer_30b_auth_adc]

# [START hypercomputer_tpu_train_muse_glimmer_30b_install_cluster_toolkit]
OS=$(uname -s | tr '[:upper:]' '[:lower:]')
case "${OS}" in
  darwin) OS="mac" ;;
esac
ARCH=$(uname -m)
case "${ARCH}" in
  x86_64) ARCH="amd64" ;;
  arm64|aarch64) ARCH="arm64" ;;
esac
mkdir -p "${WORK_DIR:?}/cluster-toolkit"
curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/${CLUSTER_TOOLKIT_VERSION:?}/gcluster_bundle_${OS}_${ARCH}.tgz" \
  | tar -xz -C "${WORK_DIR:?}/cluster-toolkit"
"${WORK_DIR:?}/cluster-toolkit/gcluster" --version
# [END hypercomputer_tpu_train_muse_glimmer_30b_install_cluster_toolkit]

# [START hypercomputer_tpu_train_muse_glimmer_30b_clone_torchtitan_home]
cd "${WORK_DIR:?}"
git clone https://github.com/google-pytorch/torchtitan.git
cd torchtitan && git checkout torch-tpu-v0.2.0
sed 's/libtpu==0.0.50/libtpu==0.0.54/' torchtitan/experiments/tpu/requirements.txt > requirements.txt.tmp \
  && mv requirements.txt.tmp torchtitan/experiments/tpu/requirements.txt
# [END hypercomputer_tpu_train_muse_glimmer_30b_clone_torchtitan_home]

# [START hypercomputer_tpu_train_muse_glimmer_30b_cd_cluster_toolkit]
cd "${WORK_DIR:?}/cluster-toolkit"
# [END hypercomputer_tpu_train_muse_glimmer_30b_cd_cluster_toolkit]

# Optional smoke test
# [START hypercomputer_tpu_train_muse_glimmer_30b_set_smoke_config]
export SMOKE_WORKLOAD_NAME="${CLUSTER_NAME:?}-smoke"
# [END hypercomputer_tpu_train_muse_glimmer_30b_set_smoke_config]

# [START hypercomputer_tpu_train_muse_glimmer_30b_submit_smoke_job]
./gcluster job submit \
  --skip-prereqs \
  --mount "${BASE_OUTPUT_DIR:?};/job-logs;rw" \
  --name "${SMOKE_WORKLOAD_NAME:?}" --cluster "${CLUSTER_NAME:?}" \
  --project "${PROJECT_ID:?}" --location "${REGION:?}" \
  --restarts 0 \
  --compute-type v6e-32 --topology "${TOPOLOGY:?}" --num-slices 1 \
  --image "${WORKLOAD_IMAGE:?}" \
  --gke-disable-parallel-containers \
  --env=PYTHONUNBUFFERED=1 \
  --env="WORKERS_0_HOSTNAME=${SMOKE_WORKLOAD_NAME:?}-main-job-0-0.${SMOKE_WORKLOAD_NAME:?}" \
  --env=JAX_PLATFORMS= \
  --env="TORCHRUN_WORKLOAD_OVERRIDE=--training.steps=30 --dump-folder=/job-logs/${SMOKE_WORKLOAD_NAME:?} --metrics.save-tb-folder=tb --metrics.enable-tensorboard --debug.save-config-file=torchtitan_config.json --module=torchtitan.experiments.tpu.muse_glimmer --config=muse_glimmer_debugmodel" \
  --command "torchrun --nnodes=${NNODES:?} --nproc_per_node=${NPROC_PER_NODE:?} --rdzv_backend=static --rdzv_endpoint=\${WORKERS_0_HOSTNAME}:29501 --node_rank=\${TPU_WORKER_ID} -m torchtitan.experiments.tpu.train \${TORCHRUN_WORKLOAD_OVERRIDE}"
# [END hypercomputer_tpu_train_muse_glimmer_30b_submit_smoke_job]

# [START hypercomputer_tpu_train_muse_glimmer_30b_verify_smoke_job]
kubectl wait --for=condition=Ready pod \
  -l "jobset.sigs.k8s.io/jobset-name=${SMOKE_WORKLOAD_NAME:?},batch.kubernetes.io/job-completion-index=0,jobset.sigs.k8s.io/job-index=0" \
  --timeout=300s
kubectl logs -f \
  -l "jobset.sigs.k8s.io/jobset-name=${SMOKE_WORKLOAD_NAME:?},batch.kubernetes.io/job-completion-index=0,jobset.sigs.k8s.io/job-index=0" \
  -c workload-container
kubectl get jobset,pods
gcloud storage ls -r "${BASE_OUTPUT_DIR:?}/${SMOKE_WORKLOAD_NAME:?}/"
# [END hypercomputer_tpu_train_muse_glimmer_30b_verify_smoke_job]

# [START hypercomputer_tpu_train_muse_glimmer_30b_stream_logs]
kubectl logs -f \
  -l "jobset.sigs.k8s.io/jobset-name=${WORKLOAD_NAME:?},batch.kubernetes.io/job-completion-index=0,jobset.sigs.k8s.io/job-index=0" \
  -c workload-container
# [END hypercomputer_tpu_train_muse_glimmer_30b_stream_logs]

# [START hypercomputer_tpu_train_muse_glimmer_30b_delete_resources]
gcloud storage rm -r "gs://${BUCKET_NAME:?}" "gs://${TF_STATE_BUCKET:?}" && \
  gcloud artifacts repositories delete "${AR_REPO:?}" --location "${REGION:?}" --project "${PROJECT_ID:?}" --quiet && \
  rm -rf "${WORK_DIR:?}/tb-logs" "${WORK_DIR:?}/tb-venv"
# [END hypercomputer_tpu_train_muse_glimmer_30b_delete_resources]

# [START hypercomputer_tpu_train_muse_glimmer_30b_download_tensorboard]
mkdir -p "${WORK_DIR:?}/tb-logs" && \
  gcloud storage cp --recursive "${BASE_OUTPUT_DIR:?}/${WORKLOAD_NAME:?}/tb" "${WORK_DIR:?}/tb-logs"
# [END hypercomputer_tpu_train_muse_glimmer_30b_download_tensorboard]

# [START hypercomputer_tpu_train_muse_glimmer_30b_launch_tensorboard]
python3 -m venv "${WORK_DIR:?}/tb-venv" && \
  "${WORK_DIR:?}/tb-venv/bin/pip" install tensorboard && \
  "${WORK_DIR:?}/tb-venv/bin/tensorboard" --logdir "${WORK_DIR:?}/tb-logs" --port 8080
# [END hypercomputer_tpu_train_muse_glimmer_30b_launch_tensorboard]
