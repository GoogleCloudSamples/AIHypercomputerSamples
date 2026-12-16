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

type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
_aihc_require_env "pt-cuj-003-qwen"

# Ensure JobSet and Kueue controllers are ready before workload submission
kubectl wait --for=condition=Available --timeout=300s deployment/jobset-controller-manager -n jobset-system
kubectl wait --for=condition=Available --timeout=300s deployment/kueue-controller-manager -n kueue-system

echo "[$(date)] ==================== Submitting Training Workload... ===================="
# [START hypercomputer_tpu_tune_qwen3_30b_rl_train]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  [ "${AIHC_ENV_OK:-}" = "1" ] || [ ! -f "${HOME}/.config/aihypercomputer/$1.env" ] || . "${HOME}/.config/aihypercomputer/$1.env"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
if _aihc_require_env "pt-cuj-003-qwen"; then
  export RL_JOB_NAME="${RL_JOB_NAME:-qw-rl-$(date +%m%d%H%M%S)}"
  export RUN_NAME="${RUN_NAME:-${RL_JOB_NAME}}"

  if [ "$(printf '%s' "${RL_JOB_NAME}" | wc -c | tr -d '[:space:]')" -gt 22 ]; then
    printf 'Error: RL_JOB_NAME (%s) exceeds the 22-character Pathways JobSet limit.\n' "${RL_JOB_NAME}" >&2
    false
  elif ! kubectl get secret hf-secret >/dev/null 2>&1 || [ ! -f "./gke-templates/pathways_jobset.tmpl" ]; then
    printf 'Error: hf-secret or ./gke-templates/pathways_jobset.tmpl is missing. Run Step 1 of "Convert the model to MaxText format" first.\n' >&2
    false
  elif [ "${RESUME:-0}" != "1" ] && gcloud storage ls "gs://${GCS_BUCKET:?}/${MODEL_NAME:?}/trained/${RUN_NAME}/checkpoints/actor/" >/dev/null 2>&1; then
    printf 'Error: checkpoints already exist at gs://%s/%s/trained/%s/checkpoints/actor/.\n' "${GCS_BUCKET}" "${MODEL_NAME}" "${RUN_NAME}" >&2
    printf 'Unset RUN_NAME and RL_JOB_NAME for a fresh run, or export RESUME=1 to resume intentionally.\n' >&2
    false
  elif ! _jobsets_json="$(kubectl get jobsets.jobset.x-k8s.io -o json)"; then
    printf 'Error: unable to query active JobSets. Verify cluster credentials first.\n' >&2
    false
  else
    _active_jobs="$(printf '%s' "${_jobsets_json}" | python3 -c '
import json, sys
data = json.load(sys.stdin)
terminal = {"Completed", "JobSetCompleted", "Succeeded", "Failed", "JobSetFailed"}
active = []
for item in data.get("items", []):
    if item.get("metadata", {}).get("deletionTimestamp"):
        continue
    conds = item.get("status", {}).get("conditions") or []
    if not any(c.get("status") == "True" and c.get("type") in terminal for c in conds):
        active.append(item.get("metadata", {}).get("name", "<unknown>"))
print(" ".join(active))
')"
    if [ -n "${_active_jobs}" ]; then
      printf 'Error: active workload(s) still holding the TPU slice: %s\n' "${_active_jobs}" >&2
      printf 'Wait for completion or cancel with ./gcluster job cancel <JOB_NAME> before starting training.\n' >&2
      ./gcluster job list
      false
    else
      (
        umask 077
        mkdir -p "${HOME}/.config/aihypercomputer"
        _state_file="${HOME}/.config/aihypercomputer/qwen3-30b-rl.run_state"
        _tmp="$(mktemp "${HOME}/.config/aihypercomputer/.qwen3-30b-rl.run_state.XXXXXX")" || exit 1
        if [ -f "${_state_file}" ]; then
          grep -v -E '^export (RL_JOB_NAME|RUN_NAME)=' "${_state_file}" > "${_tmp}" 2>/dev/null || true
        fi
        printf 'export RL_JOB_NAME=%q\nexport RUN_NAME=%q\n' "${RL_JOB_NAME}" "${RUN_NAME}" >> "${_tmp}"
        mv -f "${_tmp}" "${_state_file}"
      )

      # Note: Container memory limit (190Gi) and HF_TOKEN secretKeyRef are configured
      # via ./gke-templates/pathways_jobset.tmpl. The two inline Python patches below
      # are pinned workarounds for tpu_post_training:0.2.4 (Tunix reshard_chunk_size
      # propagation and MaxText RL Adafactor optimizer) to prevent OOM on v6e-32.
      ./gcluster job submit \
        --name="${RL_JOB_NAME}" \
        --num-slices=1 \
        --image="${CLOUD_IMAGE_NAME:?}" \
        --compute-type="${COMPUTE_TYPE:?}" \
        --topology="${TOPOLOGY:?}" \
        --pathways \
        --pathways-gcs-location="gs://${GCS_BUCKET:?}/pathways/" \
        --gke-custom-templates-path="./gke-templates" \
        --gke-ttl-after-finished="24h" \
        --restarts=0 \
        --env="GRPC_DNS_RESOLVER=native" \
        --env="FLAGS_pathways_enforce_subset_devices_form_subslice=false" \
        --pathways-proxy-env="GRPC_DNS_RESOLVER=native" \
        --pathways-proxy-env="FLAGS_pathways_enforce_subset_devices_form_subslice=false" \
        --pathways-server-env="GRPC_DNS_RESOLVER=native" \
        --pathways-server-env="FLAGS_pathways_enforce_subset_devices_form_subslice=false" \
        --pathways-worker-env="GRPC_DNS_RESOLVER=native" \
        --pathways-worker-env="FLAGS_pathways_enforce_subset_devices_form_subslice=false" \
        --command="export VLLM_HOST_IP=\$(hostname -I | awk '{print \$1}') && \
          export VLLM_ENABLE_V1_MULTIPROCESSING=0 && \
          python3 -c \"import pathlib, tunix.generate.vllm_sampler as vs; p = pathlib.Path(vs.__file__); s = p.read_text(); s2 = s.replace('reshard_chunk_size: Optional[int] = None', 'reshard_chunk_size: Optional[int] = 4').replace('reshard_chunk_size=self.config.reshard_chunk_size', 'reshard_chunk_size=4'); p.write_text(s2) if s2 != s else None\" && \
          python3 -c \"import pathlib, re; p = pathlib.Path('/deps/src/maxtext/trainers/post_train/rl/utils_rl.py'); s = p.read_text(); s2 = re.sub('optax[.]adamw[(][^)]+[)]', 'optax.adafactor(learning_rate=learning_rate)', s); p.write_text(s2) if s2 != s else None\" && \
          JAX_PLATFORMS=proxy,cpu ENABLE_PATHWAYS_PERSISTENCE=1 \
          python3 -m maxtext.trainers.post_train.rl.train_rl \
          run_name=${RUN_NAME} \
          base_output_directory=gs://${GCS_BUCKET}/${MODEL_NAME:?}/trained/ \
          model_name=${MODEL_NAME} \
          load_parameters_path=gs://${GCS_BUCKET}/${MODEL_NAME}/max-text-format/0/items/ \
          data_template_path=maxtext/examples/chat_templates/openmathinstruct2_rl.json \
          num_batches=${NUM_BATCHES:?} \
          num_test_batches=1 \
          batch_size=8 \
          train_micro_batch_size=8 \
          max_target_length=512 \
          max_prefill_predict_length=256 \
          mu_dtype=bfloat16 \
          grad_dtype=bfloat16 \
          rollout_tensor_parallelism=1 \
          rollout_expert_parallelism=4 \
          trainer_devices_fraction=0.5 \
          sampler_devices_fraction=0.5 \
          tokenizer_path='Qwen/Qwen3-30B-A3B-Instruct-2507' \
          ici_tensor_parallelism=2 \
          ici_expert_parallelism=4 \
          ici_fsdp_parallelism=-1 \
          hbm_utilization_vllm=0.55 \
          remat_policy=full \
          async_scheduling=False \
          allow_split_physical_axes=true \
          ragged_gather_reduce_fallback=True \
          enable_dp_attention=False \
          decode_sampling_temperature=0.8 \
          decode_sampling_top_k=50 \
          decode_sampling_nucleus_p=0.95 \
          learning_rate=2e-5 \
          learning_rate_schedule_steps=100 \
          rl.num_generations=4 \
          rl.reshard_chunk_size=4 \
          debug=True \
          vllm_hf_overrides='{\"architectures\": [\"MaxTextForCausalLM\"]}' \
          vllm_additional_config=\"{'maxtext_config': {'model_name': '${MODEL_NAME}', 'model_call_mode': 'inference', 'enable_dp_attention': false, 'allow_split_physical_axes': true, 'use_ragged_sort': false, 'ragged_gather_reduce_fallback': true, 'prefuse_moe_weights': true, 'weight_dtype': 'bfloat16'}}\""
    fi
  fi
fi
# [END hypercomputer_tpu_tune_qwen3_30b_rl_train]
echo "[$(date)] ==================== Training Workload submitted (${RL_JOB_NAME}, run_name=${RUN_NAME}). ===================="

echo "[$(date)] ==================== Waiting for Training Workload to Start... ===================="
POD_SELECTOR="jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME},jobset.sigs.k8s.io/replicatedjob-name=pathways-head"
POD_NAME=""
START_DEADLINE=$((SECONDS + 600))
while [ "${SECONDS}" -lt "${START_DEADLINE}" ]; do
  POD_NAME=$(kubectl get pods -l "${POD_SELECTOR}" -o jsonpath="{.items[0].metadata.name}" 2>/dev/null || true)
  if [ -n "${POD_NAME}" ]; then
    POD_PHASE=$(kubectl get pod "${POD_NAME}" -o jsonpath='{.status.phase}' 2>/dev/null || true)
    WAIT_REASON=$(kubectl get pod "${POD_NAME}" -o jsonpath='{.status.containerStatuses[*].state.waiting.reason} {.status.initContainerStatuses[*].state.waiting.reason}' 2>/dev/null || true)
    case " ${POD_PHASE} ${WAIT_REASON} " in
      *" Failed "*|*" CrashLoopBackOff "*|*" ImagePullBackOff "*|*" ErrImagePull "*|*" InvalidImageName "*|*" CreateContainerConfigError "*)
        echo "ERROR: Training pod ${POD_NAME} entered a terminal error state (phase=${POD_PHASE}, reasons=${WAIT_REASON})." >&2
        kubectl describe pod "${POD_NAME}" >&2 || true
        exit 1
        ;;
    esac
    if [ "${POD_PHASE}" = "Running" ] || [ "${POD_PHASE}" = "Succeeded" ]; then
      echo "Training pod ${POD_NAME} is ${POD_PHASE}."
      break
    fi
  fi
  sleep 5
done

if [ -z "${POD_NAME}" ]; then
  echo "ERROR: Training pod for ${RL_JOB_NAME} was not created within 600s." >&2
  exit 1
fi

echo "[$(date)] ==================== Streaming Training Logs... ===================="
# Stream logs in a bounded reconnect loop (4h max) so XLA compilation silent pauses don't prematurely end the script
LOG_DEADLINE=$((SECONDS + 14400))
while true; do
  CONTAINER_STATE=$(kubectl get pod "${POD_NAME}" -o jsonpath='{.status.containerStatuses[?(@.name=="workload-container")].state.terminated.reason}' 2>/dev/null || true)
  if [ -n "${CONTAINER_STATE}" ]; then
    break
  fi

  if [ "${SECONDS}" -ge "${LOG_DEADLINE}" ]; then
    echo "ERROR: Timed out after 14400s waiting for training pod ${POD_NAME} to finish." >&2
    exit 1
  fi

  kubectl logs -f "${POD_NAME}" -c workload-container --tail=100 2>/dev/null || true

  CONTAINER_STATE=$(kubectl get pod "${POD_NAME}" -o jsonpath='{.status.containerStatuses[?(@.name=="workload-container")].state.terminated.reason}' 2>/dev/null || true)
  if [ -n "${CONTAINER_STATE}" ]; then
    break
  fi

  sleep 10
done

echo "Checking final job status..."
EXIT_CODE=""
for _ in {1..30}; do
  EXIT_CODE=$(kubectl get pod "${POD_NAME}" -o jsonpath='{.status.containerStatuses[?(@.name=="workload-container")].state.terminated.exitCode}' 2>/dev/null || true)
  if [ -n "${EXIT_CODE}" ]; then
    break
  fi
  sleep 2
done

if [ "${EXIT_CODE}" != "0" ]; then
  echo "ERROR: Training container did not succeed (Exit Code: ${EXIT_CODE:-unknown})." >&2
  kubectl get pod "${POD_NAME}" -o yaml | grep -A 15 containerStatuses || true
  exit 1
fi
echo "[$(date)] ==================== Training Workload completed successfully. ===================="
