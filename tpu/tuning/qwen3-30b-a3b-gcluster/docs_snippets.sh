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

# [START hypercomputer_tpu_tune_qwen3_30b_rl_authenticate]
gcloud auth login --no-launch-browser
gcloud auth application-default login --no-launch-browser
gcloud config set project "${PROJECT:?}"
if [ -f "${HOME}/.config/gcloud/application_default_credentials.json" ]; then
  gcloud auth application-default set-quota-project "${PROJECT:?}"
fi
grep -Fq '"gcr.io"' "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker gcr.io --quiet
grep -Fq "\"${REGION:?}-docker.pkg.dev\"" "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet
# [END hypercomputer_tpu_tune_qwen3_30b_rl_authenticate]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_auth_login]
gcloud auth login --no-launch-browser
# [END hypercomputer_tpu_tune_qwen3_30b_rl_auth_login]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_auth_adc]
gcloud auth application-default login --no-launch-browser
# [END hypercomputer_tpu_tune_qwen3_30b_rl_auth_adc]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_configure_project]
gcloud config set project "${PROJECT:?}"
if [ -f "${HOME}/.config/gcloud/application_default_credentials.json" ]; then
  gcloud auth application-default set-quota-project "${PROJECT:?}"
fi
grep -Fq '"gcr.io"' "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker gcr.io --quiet
grep -Fq "\"${REGION:?}-docker.pkg.dev\"" "${HOME}/.docker/config.json" 2>/dev/null || gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet
# [END hypercomputer_tpu_tune_qwen3_30b_rl_configure_project]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]
cp examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml .
# [END hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]
python3 - gke-tpu-v6e-advanced.yaml <<'PY'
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
# [END hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]
./gcluster deploy gke-tpu-v6e-advanced.yaml \
    --vars project_id="${PROJECT:?}" \
    --vars deployment_name="${CLUSTER_NAME:?}" \
    --vars region="${REGION:?}" \
    --vars zone="${ZONE:?}" \
    --vars num_slices="${CLUSTER_NODEPOOL_COUNT:?}" \
    --vars tpu_topology="${TOPOLOGY:?}" \
    --vars authorized_cidr="${AUTHORIZED_CIDR:-0.0.0.0/0}" \
    --vars reservation="${RESERVATION:-}" \
    --download-dependencies \
    -l IGNORE --auto-approve -w
# [END hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]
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
om = (
    "            - name: workload-container\n              image: {" "{.FullImageName}}\n"
    "              imagePullPolicy: Always\n              securityContext:\n                privileged: true\n"
    "              resources:\n                limits:\n                  cpu: \"24\"\n                  memory: \"100Gi\"\n"
)
nm = om.replace('memory: "100Gi"', 'memory: "190Gi"')
if nm not in pw:
    if om not in pw:
        raise SystemExit("Error: workload-container resources block not found in pathways_jobset.tmpl")
    pw = pw.replace(om, nm, 1)
pw_p.write_text(pw)
PY
# [END hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_model_logs]
# Use the list command to check status
./gcluster job list

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs qwen-hf-to-mt --main-only -f
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_model_logs]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_converted_model]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/max-text-format/0/"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_converted_model]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_train_logs_v2]
# Use the list command to check status (stays "Suspended" for 3 to 5 minutes while the CPU node pool scales up)
./gcluster job list

# Ensure kubectl credentials are configured
gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
    --location="${REGION:?}" \
    --project="${PROJECT:?}"

kubectl wait --for=condition=Ready pod \
    -l "jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME:?},jobset.sigs.k8s.io/replicatedjob-name=pathways-head" \
    --timeout=600s
kubectl logs -f \
    -l "jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME:?},jobset.sigs.k8s.io/replicatedjob-name=pathways-head" \
    -c workload-container
# [END hypercomputer_tpu_tune_qwen3_30b_rl_train_logs_v2]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_training_checkpoints]
gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/${RUN_NAME:?}/checkpoints/actor/${NUM_BATCHES:?}/"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_training_checkpoints]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_hf_logs]
# Use the list command to check status
./gcluster job list

# Check progress of the job (--main-only targets the coordinator pod (Job Index 0, Pod Index 0) to avoid duplicate logs from other workers)
./gcluster job logs qwen-mt-to-hf --main-only -f
# The trained model is now available in gs://${GCS_BUCKET}/${MODEL_NAME}/hf-trained/
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_hf_logs]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_hf_weights]
gcloud storage ls -r -l --readable-sizes "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/hf-trained/${RUN_NAME:?}/"
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_hf_weights]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_cleanup_storage_v2]
_cleanup_qwen_resources() {
  _err=0
  if [ -z "${PROJECT:-}" ] || [ -z "${GCS_BUCKET:-}" ] || [ -z "${CLUSTER_NAME:-}" ]; then
    echo "Error: PROJECT, GCS_BUCKET, and CLUSTER_NAME must all be set before cleanup." >&2
    return 1
  fi
  case "${PROJECT}" in YOUR_*) echo "Error: replace placeholder PROJECT before cleanup." >&2; return 1 ;; esac
  case "${GCS_BUCKET}" in YOUR_*) echo "Error: replace placeholder GCS_BUCKET before cleanup." >&2; return 1 ;; esac
  case "${CLUSTER_NAME}" in YOUR_*) echo "Error: replace placeholder CLUSTER_NAME before cleanup." >&2; return 1 ;; esac
  _proj_len="$(printf '%s' "${PROJECT}" | wc -c)"
  if [ "${_proj_len}" -lt 6 ] || [ "${_proj_len}" -gt 30 ] \
    || [ "$(printf '%s' "${PROJECT}" | LC_ALL=C tr -d 'a-z0-9-' | wc -c)" -ne 0 ]; then
    echo "Error: PROJECT '${PROJECT}' must be a valid project ID (6 to 30 lowercase letters, digits, or hyphens)." >&2
    return 1
  fi
  case "${PROJECT}" in [0-9]*|-*|*-) echo "Error: PROJECT '${PROJECT}' must start with a lowercase letter and end with a lowercase letter or digit." >&2; return 1 ;; esac
  _bkt_len="$(printf '%s' "${GCS_BUCKET}" | wc -c)"
  if [ "${_bkt_len}" -lt 3 ] || [ "${_bkt_len}" -gt 63 ] \
    || [ "$(printf '%s' "${GCS_BUCKET}" | LC_ALL=C tr -d 'a-z0-9._-' | wc -c)" -ne 0 ]; then
    echo "Error: GCS_BUCKET '${GCS_BUCKET}' must be a bare bucket name (3 to 63 lowercase letters, digits, hyphens, underscores, or dots; omit gs://)." >&2
    return 1
  fi
  case "${GCS_BUCKET}" in -*|*-|.*|*.|_*|*_) echo "Error: GCS_BUCKET '${GCS_BUCKET}' must start and end with a lowercase letter or digit." >&2; return 1 ;; esac
  _clu_len="$(printf '%s' "${CLUSTER_NAME}" | wc -c)"
  if [ "${_clu_len}" -gt 40 ] \
    || [ "$(printf '%s' "${CLUSTER_NAME}" | LC_ALL=C tr -d 'a-z0-9-' | wc -c)" -ne 0 ]; then
    echo "Error: CLUSTER_NAME '${CLUSTER_NAME}' must be 1 to 40 lowercase letters, digits, or hyphens." >&2
    return 1
  fi
  case "${CLUSTER_NAME}" in [0-9]*|-*|*-) echo "Error: CLUSTER_NAME '${CLUSTER_NAME}' must start with a lowercase letter and end with a lowercase letter or digit." >&2; return 1 ;; esac
  if ! ./gcluster destroy "${CLUSTER_NAME}" --robust --auto-approve; then
    echo "Error: gcluster destroy failed; skipping further deletion and keeping ./${CLUSTER_NAME}." >&2
    echo "Check which resources remain, empty any blocking bucket owned by this deployment, then rerun this step." >&2
    return 1
  fi
  if _all_buckets="$(gcloud storage buckets list --project="${PROJECT}" --format="value(name)")"; then
    _b_rc=0
    grep -Fxq -- "${GCS_BUCKET}" <<EOF || _b_rc=$?
${_all_buckets}
EOF
    if [ "${_b_rc}" -eq 0 ]; then
      gcloud storage rm -r "gs://${GCS_BUCKET}" || _err=1
    elif [ "${_b_rc}" -eq 1 ]; then
      echo "Note: gs://${GCS_BUCKET} was not found in project ${PROJECT} (already deleted or different project)." >&2
    else
      _err=1
    fi
    _ctk_rc=0
    _ctk_buckets="$(LC_ALL=C grep -E "^(training-data|checkpoint-data)-${CLUSTER_NAME}-[0-9a-f]{8}$" <<EOF
${_all_buckets}
EOF
)" || _ctk_rc=$?
    if [ "${_ctk_rc}" -eq 0 ] && [ -n "${_ctk_buckets}" ]; then
      while IFS= read -r _b; do
        if [ -z "${_b}" ] || [ "${_b}" = "${GCS_BUCKET}" ]; then
          continue
        fi
        gcloud storage rm -r "gs://${_b}" || _err=1
      done <<EOF
${_ctk_buckets}
EOF
    elif [ "${_ctk_rc}" -gt 1 ]; then
      _err=1
    fi
  else
    _err=1
  fi
  for _sa in "${CLUSTER_NAME}-gke-wl-sa" "${CLUSTER_NAME}-gke-np-sa"; do
    _sa_email="${_sa}@${PROJECT}.iam.gserviceaccount.com"
    if _sa_out="$(gcloud iam service-accounts list --project="${PROJECT}" --filter="email=${_sa_email}" --format="value(email)")"; then
      _sa_rc=0
      grep -Fxq -- "${_sa_email}" <<EOF || _sa_rc=$?
${_sa_out}
EOF
      if [ "${_sa_rc}" -eq 0 ]; then
        gcloud iam service-accounts delete "${_sa_email}" --project="${PROJECT}" --quiet || _err=1
      elif [ "${_sa_rc}" -gt 1 ]; then
        _err=1
      fi
    else
      _err=1
    fi
  done
  if [ "${_err}" -eq 0 ]; then
    if rm -rf "${CLUSTER_NAME}" gke-tpu-v6e-advanced.yaml gke-templates; then
      echo "Cleanup complete."
    else
      _err=1
    fi
  fi
  return "${_err}"
}
_cleanup_qwen_resources
# [END hypercomputer_tpu_tune_qwen3_30b_rl_cleanup_storage_v2]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_download_tensorboard]
mkdir -p /tmp/tb-logs && \
  gcloud storage cp --recursive "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/${RUN_NAME:?}/tensorboard" /tmp/tb-logs
# [END hypercomputer_tpu_tune_qwen3_30b_rl_download_tensorboard]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_launch_tensorboard]
python3 -m venv /tmp/tb-venv && \
  /tmp/tb-venv/bin/pip install tensorboard && \
  /tmp/tb-venv/bin/tensorboard --logdir /tmp/tb-logs --port 8080
# [END hypercomputer_tpu_tune_qwen3_30b_rl_launch_tensorboard]
