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

# This file contains documentation snippets for interactive steps (such as
# authentication, log streaming in a separate terminal, verification, and
# cleanup) plus transitional copies of blueprint/cluster setup regions that
# also live in CI-tested 3_setup_cluster.sh.

# [START hypercomputer_tpu_tune_qwen3_30b_rl_authenticate]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  gcloud auth login --no-launch-browser
  gcloud auth application-default login --no-launch-browser
  gcloud config set project "${PROJECT:?}"
  gcloud auth application-default set-quota-project "${PROJECT:?}"
  gcloud auth configure-docker gcr.io --quiet
  gcloud auth configure-docker "${REGION:?}-docker.pkg.dev" --quiet
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_authenticate]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]
cp examples/gke-tpu-v6e/gke-tpu-v6e-advanced.yaml .
# [END hypercomputer_tpu_tune_qwen3_30b_rl_copy_blueprint]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]
python3 - gke-tpu-v6e-advanced.yaml <<'PY'
import os, pathlib, sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
text = text.replace("- storage.objectViewer", "- storage.admin")
text = text.replace(
    'system_node_pool_machine_type: "n2-standard-8"',
    'system_node_pool_machine_type: "e2-standard-8"',
)
if "system_node_pool_zones:" not in text:
    needle = '      system_node_pool_machine_type: "e2-standard-8"\n'
    if needle not in text:
        raise SystemExit("Error: expected system_node_pool_machine_type line not found in blueprint")
    text = text.replace(needle, needle + "      system_node_pool_zones: [$(vars.zone)]\n", 1)

for expected in (
    "- storage.admin",
    'system_node_pool_machine_type: "e2-standard-8"',
    "system_node_pool_zones: [$(vars.zone)]",
):
    if expected not in text:
        raise SystemExit(f"Error: blueprint update verification failed; missing {expected}")

tmp = path.with_suffix(".yaml.tmp")
tmp.write_text(text)
os.replace(tmp, path)
PY
# [END hypercomputer_tpu_tune_qwen3_30b_rl_update_blueprint]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  # For non-demo environments, restrict API server access to your IP:
  # export AUTHORIZED_CIDR="$(curl -fsSL https://ifconfig.me)/32"
  AUTHORIZED_CIDR="${AUTHORIZED_CIDR:-0.0.0.0/0}"
  ./gcluster deploy gke-tpu-v6e-advanced.yaml \
    --vars project_id="${PROJECT:?}" \
    --vars deployment_name="${CLUSTER_NAME:?}" \
    --vars region="${REGION:?}" \
    --vars zone="${ZONE:?}" \
    --vars num_slices="${CLUSTER_NODEPOOL_COUNT:?}" \
    --vars tpu_topology="${TOPOLOGY:?}" \
    --vars authorized_cidr="${AUTHORIZED_CIDR}" \
    --vars reservation="${RESERVATION:-}" \
    --download-dependencies \
    -l IGNORE --auto-approve -w
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_create_cluster]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  case "${HF_TOKEN:-}" in
    ""|YOUR_*|*[[:space:]]*)
      printf 'Error: HF_TOKEN is unset, contains whitespace, or uses an unreplaced placeholder. Export HF_TOKEN in this terminal first.\n' >&2
      false
      ;;
    *)
      # Fetch GKE cluster credentials for kubectl
      gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
        --location="${REGION:?}" \
        --project="${PROJECT:?}"

      # Configure gcluster job defaults
      ./gcluster job config set project "${PROJECT:?}"
      ./gcluster job config set cluster "${CLUSTER_NAME:?}"
      ./gcluster job config set location "${REGION:?}"

      # Store Hugging Face token in a Kubernetes Secret (avoiding plaintext tokens in PodSpecs)
      kubectl create secret generic hf-secret \
        --from-literal=hf_api_token="${HF_TOKEN:?}" \
        --dry-run=client -o yaml | \
        kubectl apply --server-side --field-manager=tutorial-setup --force-conflicts -f -

      # Extract gcluster GKE templates and configure HF_TOKEN secretKeyRef + 190Gi coordinator memory limit
      ./gcluster job gke-template-extract --output-dir=./gke-templates --overwrite
      python3 - ./gke-templates <<'PY'
import os, pathlib, sys

tdir = pathlib.Path(sys.argv[1])

js_path = tdir / "jobset.tmpl"
js = js_path.read_text()
secret_env_js = (
    "                - name: HF_TOKEN\n"
    "                  valueFrom:\n"
    "                    secretKeyRef:\n"
    "                      name: hf-secret\n"
    "                      key: hf_api_token\n"
)
if "name: hf-secret" not in js:
    old_block = (
        "                {" "{- if or $.Env (and $.Verbose (or $.IsTPU $.IsGPU)) }}\n"
        "                env:\n"
    )
    old_tail = (
        "                {" "{- end }}\n"
        "                {" "{- end }}\n"
        "                {" "{- end }}\n"
        "{" "{- if $.VolumeMountsYAML }}"
    )
    if old_block not in js or old_tail not in js:
        raise SystemExit("Error: expected env block not found in gke-templates/jobset.tmpl")
    js = js.replace(old_block, "                env:\n" + secret_env_js, 1)
    js = js.replace(
        old_tail,
        "                {" "{- end }}\n                {" "{- end }}\n{" "{- if $.VolumeMountsYAML }}",
        1,
    )
    tmp = js_path.with_suffix(".tmpl.tmp")
    tmp.write_text(js)
    os.replace(tmp, js_path)

pw_path = tdir / "pathways_jobset.tmpl"
pw = pw_path.read_text()
secret_env_pw = (
    "              - name: HF_TOKEN\n"
    "                valueFrom:\n"
    "                  secretKeyRef:\n"
    "                    name: hf-secret\n"
    "                    key: hf_api_token\n"
)
if "name: hf-secret" not in pw:
    wc_idx = pw.find("- name: workload-container")
    if wc_idx == -1:
        raise SystemExit("Error: workload-container not found in gke-templates/pathways_jobset.tmpl")
    anchor = "              - name: PATHWAYS_HEAD\n"
    env_idx = pw.find(anchor, wc_idx)
    if env_idx == -1:
        raise SystemExit("Error: PATHWAYS_HEAD env not found in workload-container")
    pw = pw[:env_idx] + secret_env_pw + pw[env_idx:]

old_mem = (
    "            - name: workload-container\n"
    "              image: {" "{.FullImageName}}\n"
    "              imagePullPolicy: Always\n"
    "              securityContext:\n"
    "                privileged: true\n"
    "              resources:\n"
    "                limits:\n"
    "                  cpu: \"24\"\n"
    "                  memory: \"100Gi\"\n"
)
new_mem = old_mem.replace('memory: "100Gi"', 'memory: "190Gi"')
if new_mem not in pw:
    if old_mem not in pw:
        raise SystemExit("Error: workload-container resources block not found in pathways_jobset.tmpl")
    pw = pw.replace(old_mem, new_mem, 1)

tmp = pw_path.with_suffix(".tmpl.tmp")
tmp.write_text(pw)
os.replace(tmp, pw_path)
PY
      ;;
  esac
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_configure_defaults]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_model_logs]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  if [ -f "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state" ]; then
    # shellcheck disable=SC1090
    . "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
  fi
  # Use the list command to check status
  ./gcluster job list
  if [ -z "${H2M_JOB_NAME:-}" ]; then
    printf 'Error: H2M_JOB_NAME is unset. Submit the conversion job first or export H2M_JOB_NAME.\n' >&2
    false
  else
    # Stream coordinator pod logs (Job Index 0, Pod Index 0)
    ./gcluster job logs "${H2M_JOB_NAME}" --main-only -f
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_model_logs]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_converted_model]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  gcloud storage ls -r "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/max-text-format/"
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_converted_model]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_train_logs_v2]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  if [ -f "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state" ]; then
    # shellcheck disable=SC1090
    . "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
  fi
  if [ -z "${RL_JOB_NAME:-}" ]; then
    printf 'Error: RL_JOB_NAME is unset. Submit the training job first or export RL_JOB_NAME.\n' >&2
    false
  else
    # Check status (initially shows "Suspended" briefly while the Pathways CPU node pool scales up)
    ./gcluster job list

    # Ensure kubectl credentials are configured
    gcloud container clusters get-credentials "${CLUSTER_NAME:?}" \
      --location="${REGION:?}" \
      --project="${PROJECT:?}"

    # Wait for the scoped Pathways head pod to be created and ready (fails fast on terminal pod errors)
    _selector="jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME},jobset.sigs.k8s.io/replicatedjob-name=pathways-head"
    _deadline=$((SECONDS + 600))
    _pod_name=""
    _pod_ok=0
    while [ "${SECONDS}" -lt "${_deadline}" ]; do
      _pod_name="$(kubectl get pods -l "${_selector}" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
      if [ -n "${_pod_name}" ]; then
        _phase="$(kubectl get pod "${_pod_name}" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
        _wait_reasons="$(kubectl get pod "${_pod_name}" -o jsonpath='{.status.containerStatuses[*].state.waiting.reason} {.status.initContainerStatuses[*].state.waiting.reason}' 2>/dev/null || true)"
        case " ${_phase} ${_wait_reasons} " in
          *" Failed "*|*" CrashLoopBackOff "*|*" ImagePullBackOff "*|*" ErrImagePull "*|*" InvalidImageName "*|*" CreateContainerConfigError "*)
            printf 'Error: training pod %s failed (phase=%s, reasons=%s).\n' "${_pod_name}" "${_phase}" "${_wait_reasons}" >&2
            kubectl describe pod "${_pod_name}" >&2
            break
            ;;
        esac
        if [ "${_phase}" = "Running" ] || [ "${_phase}" = "Succeeded" ]; then
          _pod_ok=1
          break
        fi
      fi
      sleep 5
    done

    if [ "${_pod_ok}" -ne 1 ]; then
      printf 'Error: Pathways head pod for %s did not reach Running/Succeeded within 600s.\n' "${RL_JOB_NAME}" >&2
      false
    else
      # Stream training logs (runs for NUM_BATCHES steps, 50 by default; wait for
      # "Post RL Training: ... mean_reward=..." and job status Succeeded before converting to Hugging Face)
      kubectl logs -f "${_pod_name}" -c workload-container
    fi
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_train_logs_v2]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_training_checkpoints]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  if [ -z "${RUN_NAME:-}" ] && [ -f "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state" ]; then
    # shellcheck disable=SC1090
    . "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
  fi
  if [ -z "${RUN_NAME:-}" ]; then
    printf 'Error: RUN_NAME is unset. Export RUN_NAME from your completed training run first.\n' >&2
    false
  else
    gcloud storage ls -r "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/${RUN_NAME}/checkpoints/actor/"
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_training_checkpoints]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_convert_hf_logs]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  if [ -f "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state" ]; then
    # shellcheck disable=SC1090
    . "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
  fi
  # Use the list command to check status
  ./gcluster job list
  if [ -z "${M2H_JOB_NAME:-}" ]; then
    printf 'Error: M2H_JOB_NAME is unset. Submit the Hugging Face conversion job first or export M2H_JOB_NAME.\n' >&2
    false
  else
    # Stream coordinator pod logs (Job Index 0, Pod Index 0)
    ./gcluster job logs "${M2H_JOB_NAME}" --main-only -f
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_convert_hf_logs]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_verify_hf_weights]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  if [ -z "${RUN_NAME:-}" ] && [ -f "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state" ]; then
    # shellcheck disable=SC1090
    . "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
  fi
  if [ -z "${RUN_NAME:-}" ]; then
    printf 'Error: RUN_NAME is unset. Export RUN_NAME from your completed training run first.\n' >&2
    false
  else
    gcloud storage ls -r -l --readable-sizes "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/hf-trained/${RUN_NAME}/"
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_verify_hf_weights]

# [START hypercomputer_tpu_tune_qwen3_30b_rl_cleanup_storage_v2]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "qwen3-30b-rl"; then
  _cleanup_err=0
  # Remove Kubernetes secret if the cluster is still reachable
  kubectl delete secret hf-secret --ignore-not-found 2>/dev/null || true

  # Destroy the Cluster Toolkit deployment
  ./gcluster destroy "${CLUSTER_NAME:?}" --robust --auto-approve || _cleanup_err=1

  # Delete your Cloud Storage bucket and any blueprint-created data/checkpoint buckets
  if _all_buckets="$(gcloud storage buckets list --project="${PROJECT:?}" --format="value(name)" 2>&1)"; then
    _buckets="$(printf '%s\n' "${_all_buckets}" \
      | grep -E "^(training-data|checkpoint-data)-${CLUSTER_NAME}-|^${GCS_BUCKET:?}$" || true)"
    if [ -n "${_buckets}" ]; then
      while IFS= read -r _bucket; do
        [ -n "${_bucket}" ] || continue
        gcloud storage rm -r "gs://${_bucket}" || _cleanup_err=1
      done <<EOF
${_buckets}
EOF
    fi
  else
    printf 'Error listing Cloud Storage buckets in project %s:\n%s\n' "${PROJECT}" "${_all_buckets}" >&2
    _cleanup_err=1
  fi

  # Delete any dangling Cluster Toolkit service accounts left after destroy.
  # Use list instead of describe because IAM returns PERMISSION_DENIED
  # ("or it may not exist") rather than 404 for already-deleted accounts.
  for _sa in "${CLUSTER_NAME}-gke-wl-sa" "${CLUSTER_NAME}-gke-np-sa"; do
    _sa_email="${_sa}@${PROJECT:?}.iam.gserviceaccount.com"
    if _sa_out="$(gcloud iam service-accounts list --project="${PROJECT:?}" --filter="email=${_sa_email}" --format="value(email)" 2>&1)"; then
      if printf '%s\n' "${_sa_out}" | grep -Fxq "${_sa_email}"; then
        gcloud iam service-accounts delete "${_sa_email}" --project="${PROJECT:?}" --quiet || _cleanup_err=1
      fi
    else
      printf 'Error listing service account %s:\n%s\n' "${_sa_email}" "${_sa_out}" >&2
      _cleanup_err=1
    fi
  done

  # Verify the cluster is deleted before removing local Terraform state
  _cluster_present=0
  for _loc in "${REGION:?}" "${ZONE:?}"; do
    if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME:?}" --location="${_loc}" --project="${PROJECT:?}" 2>&1 >/dev/null)"; then
      _cluster_present=1
      break
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
        *) printf 'Error checking cluster %s in %s:\n%s\n' "${CLUSTER_NAME}" "${_loc}" "${_desc_err}" >&2; _cleanup_err=1 ;;
      esac
    fi
  done
  if [ "${_cluster_present}" -ne 0 ] || [ "${_cleanup_err}" -ne 0 ]; then
    printf 'Warning: cluster %s may still exist or a cleanup check failed; preserving ./%s and .ghpc (Terraform state) so you can inspect errors and re-run ./gcluster destroy.\n' "${CLUSTER_NAME}" "${CLUSTER_NAME}" >&2
    false
  else
    rm -rf .ghpc "${CLUSTER_NAME:?}" gke-tpu-v6e-advanced.yaml gke-templates gcluster examples community \
      "${HOME}/.config/aihypercomputer/qwen3-30b-rl.env" \
      "${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"

    # Confirm zero leftover clusters or tutorial buckets
    gcloud container clusters list --project="${PROJECT:?}" --filter="name=${CLUSTER_NAME:?}"
    gcloud storage buckets list --project="${PROJECT:?}" --filter="name~\"^(training-data|checkpoint-data)-${CLUSTER_NAME}-\" OR name=\"${GCS_BUCKET:?}\""
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_cleanup_storage_v2]
