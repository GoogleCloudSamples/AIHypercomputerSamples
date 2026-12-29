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

# This file contains the exact documentation snippets for checking logs,
# containing placeholders like <pod suffix> that shouldn't be executed in CI.

# [START hypercomputer_tpu_tune_gemma4_26b_rl_authenticate]
gcloud auth login --no-launch-browser
gcloud auth application-default login --no-launch-browser
gcloud config set project "${PROJECT:?}"
if [ -f "${HOME}/.config/gcloud/application_default_credentials.json" ]; then
  gcloud auth application-default set-quota-project "${PROJECT:?}"
fi
grep -Fq '"gcr.io"' "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker gcr.io --quiet
grep -Fq "\"${REGION:?}-docker.pkg.dev\"" "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet
# [END hypercomputer_tpu_tune_gemma4_26b_rl_authenticate]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_auth_login]
gcloud auth login --no-launch-browser
# [END hypercomputer_tpu_tune_gemma4_26b_rl_auth_login]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_auth_adc]
gcloud auth application-default login --no-launch-browser
# [END hypercomputer_tpu_tune_gemma4_26b_rl_auth_adc]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_configure_project]
gcloud config set project "${PROJECT:?}"
if [ -f "${HOME}/.config/gcloud/application_default_credentials.json" ]; then
  gcloud auth application-default set-quota-project "${PROJECT:?}"
fi
grep -Fq '"gcr.io"' "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker gcr.io --quiet
grep -Fq "\"${REGION:?}-docker.pkg.dev\"" "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet
# [END hypercomputer_tpu_tune_gemma4_26b_rl_configure_project]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_create_cluster]
TMP_DIR=$(mktemp -d)
BLUEPRINT_FILE="${TMP_DIR}/gke-tpu-v6e-advanced.yaml"

cp ./examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml "${BLUEPRINT_FILE}"
python3 - "${BLUEPRINT_FILE}" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
t = p.read_text().replace("- storage.objectViewer", "- storage.admin").replace(
    'system_node_pool_machine_type: "n2-standard-8"',
    'system_node_pool_machine_type: "e2-standard-8"',
)
if "system_node_pool_zones:" not in t:
    needle = '      system_node_pool_machine_type: "e2-standard-8"\n'
    if needle not in t:
        raise SystemExit("Error: system_node_pool_machine_type line not found")
    t = t.replace(needle, needle + "      system_node_pool_zones: [$(vars.zone)]\n", 1)
p.write_text(t)
PY

./gcluster deploy "${BLUEPRINT_FILE}" \
    --vars "project_id=${PROJECT:?},deployment_name=${CLUSTER_NAME:?},region=${REGION:?},zone=${ZONE:?},num_slices=${CLUSTER_NODEPOOL_COUNT:?},tpu_topology=${TOPOLOGY:?},authorized_cidr=${AUTHORIZED_CIDR:-0.0.0.0/0},reservation=${RESERVATION:-}" \
    --download-dependencies \
    -l IGNORE --auto-approve -w
# [END hypercomputer_tpu_tune_gemma4_26b_rl_create_cluster]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_configure_defaults]
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --location="${REGION:?}" --project="${PROJECT:?}"
./gcluster job config set project "${PROJECT:?}"
./gcluster job config set cluster "${CLUSTER_NAME:?}"
./gcluster job config set location "${REGION:?}"
kubectl create secret generic hf-secret \
  --from-literal=hf_api_token="${HF_TOKEN:?}" \
  --dry-run=client -o yaml | \
  kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -
./gcluster job gke-template-extract --output-dir=./gke-templates --overwrite
python3 - ./gke-templates <<'PY'
import pathlib, sys
tdir = pathlib.Path(sys.argv[1])
def secret_env(pad):
    return "".join(pad + ln + "\n" for ln in (
        "- name: HF_TOKEN", "  valueFrom:", "    secretKeyRef:", "      name: hf-secret", "      key: hf_api_token"
    ))
js_p = tdir / "jobset.tmpl"
js = js_p.read_text()
if "name: hf-secret" not in js:
    ob = "                {" "{- if or $.Env (and $.Verbose (or $.IsTPU $.IsGPU)) }}\n                env:\n"
    ot = "                {" "{- end }}\n                {" "{- end }}\n                {" "{- end }}\n{" "{- if $.VolumeMountsYAML }}"
    if ob not in js or ot not in js:
        raise SystemExit("Error: expected env block not found in jobset.tmpl")
    js = js.replace(ob, "                env:\n" + secret_env("                "), 1).replace(
        ot, "                {" "{- end }}\n                {" "{- end }}\n{" "{- if $.VolumeMountsYAML }}", 1
    )
    js_p.write_text(js)
pw_p = tdir / "pathways_jobset.tmpl"
pw = pw_p.read_text()
if "name: hf-secret" not in pw:
    wc = pw.find("- name: workload-container")
    idx = pw.find("              - name: PATHWAYS_HEAD\n", wc) if wc != -1 else -1
    if idx == -1:
        raise SystemExit("Error: PATHWAYS_HEAD env not found in pathways_jobset.tmpl")
    pw = pw[:idx] + secret_env("              ") + pw[idx:]
    pw_p.write_text(pw)
PY
# [END hypercomputer_tpu_tune_gemma4_26b_rl_configure_defaults]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_convert_model_logs]
# Use the list command to check status
./gcluster job list

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs gemma4-hf-to-mt --main-only -f
# [END hypercomputer_tpu_tune_gemma4_26b_rl_convert_model_logs]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_verify_converted_model]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/max-text-format/0/"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_verify_converted_model]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_train_logs_v2]
# Use the list command to check status (stays "Suspended" for 3 to 5 minutes while the CPU node pool scales up)
./gcluster job list

# Ensure kubectl is configured
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
  --location="${REGION:?}" \
  --project="${PROJECT:?}"

kubectl wait --for=condition=Ready pod \
    -l "jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME:?},jobset.sigs.k8s.io/replicatedjob-name=pathways-head" \
    --timeout=600s
kubectl logs -f \
    -l "jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME:?},jobset.sigs.k8s.io/replicatedjob-name=pathways-head" \
    -c workload-container
# [END hypercomputer_tpu_tune_gemma4_26b_rl_train_logs_v2]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_verify_training_checkpoints]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/${RUN_NAME:?}/checkpoints/actor/${NUM_BATCHES:?}/"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_verify_training_checkpoints]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_convert_hf_logs]
# Use the list command to check status
./gcluster job list 

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs gemma4-mt-to-hf --main-only -f
# [END hypercomputer_tpu_tune_gemma4_26b_rl_convert_hf_logs]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_verify_hf_weights]
gcloud storage ls -r -l --readable-sizes "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/hf-trained/${RUN_NAME:?}/"
# [END hypercomputer_tpu_tune_gemma4_26b_rl_verify_hf_weights]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_cleanup_storage_v2]
./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve && \
  gcloud storage rm -r "gs://${GCS_BUCKET:?}" && \
  rm -rf .ghpc "${CLUSTER_NAME:?}" gke-templates && \
  echo "Cleanup complete."
# [END hypercomputer_tpu_tune_gemma4_26b_rl_cleanup_storage_v2]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_download_tensorboard]
mkdir -p /tmp/tb-logs && \
  gcloud storage cp --recursive "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/${RUN_NAME:?}/tensorboard" /tmp/tb-logs
# [END hypercomputer_tpu_tune_gemma4_26b_rl_download_tensorboard]

# [START hypercomputer_tpu_tune_gemma4_26b_rl_launch_tensorboard]
python3 -m venv /tmp/tb-venv && \
  /tmp/tb-venv/bin/pip install tensorboard && \
  /tmp/tb-venv/bin/tensorboard --logdir /tmp/tb-logs --port 8080
# [END hypercomputer_tpu_tune_gemma4_26b_rl_launch_tensorboard]
