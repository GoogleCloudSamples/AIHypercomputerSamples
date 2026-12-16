#!/bin/bash
#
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

set -uo pipefail

# Load persisted non-secret environment when invoked standalone (or allow CI direct env injection).
if [ -f "${HOME}/.config/aihypercomputer/qwen-megatron-gke.env" ]; then
  # shellcheck disable=SC1091
  . "${HOME}/.config/aihypercomputer/qwen-megatron-gke.env"
fi
if [ -n "${PROJECT_ID:-}" ] && [ -n "${REGION:-}" ] && [ -n "${CLUSTER_NAME:-}" ] && [ -n "${BUCKET_NAME:-}" ]; then
  export AIHC_ENV_OK=1
fi

echo "Deleting Kubernetes workloads and Cloud Storage FUSE dataset/checkpoint objects..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_workload_cleanup]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
type _aihc_persist_vars >/dev/null 2>&1 || _aihc_persist_vars() {
  local _slug="$1"; shift
  local _dir="${HOME}/.config/aihypercomputer" _file="${HOME}/.config/aihypercomputer/${_slug}.env" _created=0
  if [ ! -f "${_file}" ]; then (umask 077 && mkdir -p "${_dir}") || return 1; _created=1; fi
  local _tmp _pat="" _v _val
  _tmp="$(umask 077 && mktemp "${_dir}/.${_slug}.env.XXXXXX")" || return 1
  for _v in "$@"; do _pat="${_pat:+${_pat}|}${_v}"; done
  {
    if [ "${_created}" -eq 0 ]; then
      if [ -n "${_pat}" ]; then grep -Ev "^export (${_pat})=" "${_file}" || true; else cat "${_file}"; fi
    else
      printf 'export AIHC_ENV_OK=1\n'
    fi
    for _v in "$@"; do
      case "${_v}" in HF_TOKEN|HUGGING_FACE_TOKEN|WANDB_API_KEY) continue ;; esac
      _val="$(printenv "${_v}" 2>/dev/null || true)"
      if [ -n "${_val}" ]; then printf 'export %s=%q\n' "${_v}" "${_val}"; fi
    done
  } > "${_tmp}" && mv -f "${_tmp}" "${_file}" || { rm -f "${_tmp}"; return 1; }
}

_aihc_workload_cleanup() {
  _aihc_require_env "qwen-megatron-gke" || return 1
  local _cleanup_err=0 _prefix _ls_err _desc_err="" _cluster_id=""
  if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" \
    --region="${REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    _cluster_id="$(gcloud container clusters describe "${CLUSTER_NAME}" \
      --region="${REGION}" --project="${PROJECT_ID}" --format="value(id)")" || _cleanup_err=1
    if [ -n "${_cluster_id}" ]; then
      export CLUSTER_HASH="$(printf '%s' "${_cluster_id}" | cut -c1-8)"
    fi
    # Refresh kubeconfig strictly for CLUSTER_NAME before running kubectl deletes so
    # an unrelated active kubeconfig context is never modified.
    if gcloud container clusters get-credentials "${CLUSTER_NAME}" \
      --region="${REGION}" --project="${PROJECT_ID}"; then
      export TRAINING_BUCKET="${TRAINING_BUCKET:-$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].spec.csi.volumeHandle}' 2>/dev/null || true)}"
      export CHECKPOINT_BUCKET="${CHECKPOINT_BUCKET:-$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].spec.csi.volumeHandle}' 2>/dev/null || true)}"
      kubectl delete jobset -l kueue.x-k8s.io/queue-name=a4 --ignore-not-found || _cleanup_err=1
      kubectl delete job qwen3-data-prep --ignore-not-found || _cleanup_err=1
    else
      printf 'Error: could not fetch credentials for cluster "%s".\n' "${CLUSTER_NAME}" >&2
      _cleanup_err=1
    fi
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
        printf 'Cluster "%s" is not found or already deleted; skipping kubectl workload deletion.\n' "${CLUSTER_NAME}" >&2
        ;;
      *)
        printf 'Error checking cluster "%s":\n%s\n' "${CLUSTER_NAME}" "${_desc_err}" >&2
        _cleanup_err=1
        ;;
    esac
  fi
  _aihc_persist_vars "qwen-megatron-gke" CLUSTER_HASH TRAINING_BUCKET CHECKPOINT_BUCKET
  local _prefixes=()
  if [ -n "${TRAINING_BUCKET:-}" ]; then
    _prefixes+=("gs://${TRAINING_BUCKET}/dataset" "gs://${TRAINING_BUCKET}/tokenizer")
  fi
  if [ -n "${CHECKPOINT_BUCKET:-}" ]; then
    if [ -n "${RUN_NAME:-}" ]; then
      _prefixes+=("gs://${CHECKPOINT_BUCKET}/${RUN_NAME}")
    fi
    _prefixes+=("gs://${CHECKPOINT_BUCKET}/qwen3-30b-a3b" "gs://${CHECKPOINT_BUCKET}/data-cache" "gs://${CHECKPOINT_BUCKET}/tb-logs")
  fi
  for _prefix in ${_prefixes[@]+"${_prefixes[@]}"}; do
    if _ls_err="$(gcloud storage ls "${_prefix}" 2>&1 >/dev/null)"; then
      gcloud storage rm --recursive "${_prefix}" || _cleanup_err=1
    else
      case "${_ls_err}" in
        *matched\ no\ objects*|*One\ or\ more\ URLs\ matched\ no*|*not\ found*|*404*) ;;
        *)
          printf 'Warning: failed to inspect %s before cleanup:\n%s\n' "${_prefix}" "${_ls_err}" >&2
          _cleanup_err=1
          ;;
      esac
    fi
  done
  [ "${_cleanup_err}" -eq 0 ] || return 1
}

_aihc_workload_cleanup
# [END hypercomputer_gpu_train_qwen_megatron_gke_workload_cleanup]
cluster_hash="${CLUSTER_HASH:-}"

# Helpers for org-policy environments with externally enforced ANP firewall rules and
# bounded destroy timeouts. Standard projects without external ANP firewalls bypass the
# watcher and pre-delete path and run `./gcluster destroy` directly.
fw_watcher_pid=""
destroy_watchdog_pid=""
destroy_timeout="${GCLUSTER_DESTROY_TIMEOUT:-1800}"

kill_tree() {
  local pid="$1"
  local child
  if command -v pgrep >/dev/null 2>&1; then
    for child in $(pgrep -P "${pid}" 2>/dev/null || true); do
      kill_tree "${child}"
    done
  fi
  kill -TERM "${pid}" 2>/dev/null || true
}

start_anp_fw_watcher() {
  if [[ -z "${cluster_hash}" || -n "${fw_watcher_pid}" ]]; then
    return 0
  fi
  # Scope strictly to gke-anp-<hash>-* (never ${CLUSTER_NAME}-net-0, which
  # `gcluster destroy --robust` deletes itself; concurrent deletes cause GCE 400).
  (
    while true; do
      rules=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
        --filter="network ~ gke-anp-${cluster_hash}" --format="value(name)" 2>/dev/null || true)
      if [[ -n "${rules}" ]]; then
        echo "${rules}" | xargs gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
      fi
      sleep 3
    done
  ) &
  fw_watcher_pid=$!
}

stop_anp_fw_watcher() {
  if [[ -n "${fw_watcher_pid}" ]]; then
    kill_tree "${fw_watcher_pid}"
    wait "${fw_watcher_pid}" 2>/dev/null || true
    fw_watcher_pid=""
  fi
}

stop_destroy_watchdog() {
  if [[ -n "${destroy_watchdog_pid}" ]]; then
    kill_tree "${destroy_watchdog_pid}"
    wait "${destroy_watchdog_pid}" 2>/dev/null || true
    destroy_watchdog_pid=""
  fi
}

delete_gke_cluster_with_gcloud() {
  for attempt in 1 2; do
    if ! gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      return 0
    fi
    gcloud container clusters delete "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" --quiet && return 0
    echo "gcloud cluster delete attempt ${attempt} failed; waiting 10s before retrying..." >&2
    sleep 10
  done
  return 1
}

cleanup_bg_jobs() {
  stop_destroy_watchdog
  stop_anp_fw_watcher
}
trap cleanup_bg_jobs EXIT

# Auto-detect externally enforced firewall rules on GKE ANP VPCs.
# Override explicitly with PRE_DELETE_GKE_CLUSTER=true|false if needed.
use_pre_delete="false"
if [[ "${PRE_DELETE_GKE_CLUSTER:-auto}" == "true" ]]; then
  use_pre_delete="true"
elif [[ "${PRE_DELETE_GKE_CLUSTER:-auto}" == "auto" && -n "${cluster_hash}" ]]; then
  anp_firewalls=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
    --filter="network ~ gke-anp-${cluster_hash}" --format="value(name)" 2>/dev/null || true)
  if [[ -n "${anp_firewalls}" ]]; then
    use_pre_delete="true"
  fi
fi

if [[ "${use_pre_delete}" == "true" ]]; then
  echo "Detected external firewall rules on GKE ANP networks (gke-anp-${cluster_hash}). Pre-deleting GKE cluster before running gcluster destroy..."
  start_anp_fw_watcher
  delete_gke_cluster_with_gcloud || true
  # Stop the ANP watcher before gcluster destroy so no concurrent firewall mutations run.
  stop_anp_fw_watcher
fi

echo "Destroying the Cluster Toolkit deployment..."
destroy_ok="false"
if [[ -d "cluster-toolkit/${CLUSTER_NAME}" && -x "cluster-toolkit/gcluster" ]]; then
  cd cluster-toolkit
  (
# [START hypercomputer_gpu_train_qwen_megatron_gke_cluster_cleanup]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}
_aihc_require_env "qwen-megatron-gke" && \
  ./gcluster destroy "${CLUSTER_NAME}" --download-dependencies --robust --auto-approve
# [END hypercomputer_gpu_train_qwen_megatron_gke_cluster_cleanup]
  ) &
  destroy_pid=$!
  (
    sleep "${destroy_timeout}"
    if kill -0 "${destroy_pid}" 2>/dev/null; then
      echo "gcluster destroy exceeded ${destroy_timeout}s; terminating stuck destroy to run fallback..." >&2
      kill_tree "${destroy_pid}"
    fi
  ) &
  destroy_watchdog_pid=$!
  wait "${destroy_pid}"
  destroy_rc=$?
  stop_destroy_watchdog

  if [[ "${destroy_rc}" -eq 0 ]]; then
    destroy_ok="true"
  else
    echo "gcluster destroy exited with status ${destroy_rc}. Running fallback cluster delete and retry..." >&2
    if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
      start_anp_fw_watcher
      delete_gke_cluster_with_gcloud || true
      stop_anp_fw_watcher
    fi
    for attempt in 1 2; do
      if ./gcluster destroy "${CLUSTER_NAME}" --download-dependencies --robust --auto-approve; then
        destroy_ok="true"
        break
      fi
      echo "gcluster destroy retry ${attempt} failed; waiting 15s before retrying..." >&2
      sleep 15
    done
  fi
  cd ..
else
  echo "Deployment directory cluster-toolkit/${CLUSTER_NAME} not found. Checking for live GKE cluster..." >&2
  if gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    start_anp_fw_watcher
    if delete_gke_cluster_with_gcloud; then
      destroy_ok="true"
    fi
    stop_anp_fw_watcher
  else
    destroy_ok="true"
  fi
fi

# Clean up any dangling GKE ANP firewall rules, subnets, and networks.
if [[ -n "${cluster_hash}" ]]; then
  anp_rules=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
    --filter="network ~ gke-anp-${cluster_hash}" --format="value(name)" 2>/dev/null || true)
  if [[ -n "${anp_rules}" ]]; then
    echo "${anp_rules}" | xargs gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
  anp_subnets=$(gcloud compute networks subnets list --project="${PROJECT_ID}" --regions="${REGION}" \
    --filter="network ~ gke-anp-${cluster_hash}" --format="value(name)" 2>/dev/null || true)
  if [[ -n "${anp_subnets}" ]]; then
    echo "${anp_subnets}" | xargs gcloud compute networks subnets delete --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
  anp_networks=$(gcloud compute networks list --project="${PROJECT_ID}" \
    --filter="name ~ gke-anp-${cluster_hash}" --format="value(name)" 2>/dev/null || true)
  if [[ -n "${anp_networks}" ]]; then
    echo "${anp_networks}" | xargs gcloud compute networks delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
fi

# Fallback sweep for any dangling Cluster Toolkit VPC, router, NAT IPs, or service accounts.
if gcloud compute routers describe "${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  for nat in $(gcloud compute routers nats list --router="${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" --format="value(name)" 2>/dev/null || true); do
    gcloud compute routers nats delete "${nat}" --router="${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  done
  gcloud compute routers delete "${CLUSTER_NAME}-net-0-router" --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

nat_ips=$(gcloud compute addresses list --project="${PROJECT_ID}" --regions="${REGION}" \
  --filter="name ~ ^${CLUSTER_NAME}-net-0-nat-ips" --format="value(name)" 2>/dev/null || true)
if [[ -n "${nat_ips}" ]]; then
  echo "${nat_ips}" | xargs gcloud compute addresses delete --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

if gcloud compute networks subnets describe "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  gcloud compute networks subnets delete "${CLUSTER_NAME}-sub-0" --region="${REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
fi

if gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  for attempt in 1 2 3; do
    net_rules=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
      --filter="network:${CLUSTER_NAME}-net-0" --format="value(name)" 2>/dev/null || true)
    if [[ -n "${net_rules}" ]]; then
      echo "${net_rules}" | xargs gcloud compute firewall-rules delete --project="${PROJECT_ID}" --quiet 2>/dev/null || true
    fi
    if gcloud compute networks delete "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" --quiet 2>/dev/null; then
      break
    fi
    sleep 5
  done
fi

for sa in "${CLUSTER_NAME}-gke-np-sa@${PROJECT_ID}.iam.gserviceaccount.com" \
          "${CLUSTER_NAME}-gke-wl-sa@${PROJECT_ID}.iam.gserviceaccount.com"; do
  if gcloud iam service-accounts describe "${sa}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
    gcloud iam service-accounts delete "${sa}" --project="${PROJECT_ID}" --quiet 2>/dev/null || true
  fi
done

# Fail-closed gate: never delete Terraform state if gcluster destroy failed or the cluster/VPC remains.
if [[ "${destroy_ok}" != "true" ]] || \
   gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
   gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Error: infrastructure teardown did not complete cleanly. Preserving Terraform state bucket gs://${BUCKET_NAME} so you can fix any blocking errors and retry gcluster destroy." >&2
  exit 1
fi

# [START hypercomputer_gpu_train_qwen_megatron_gke_tf_bucket_cleanup]
type _aihc_require_env >/dev/null 2>&1 || _aihc_require_env() {
  local _f="${HOME}/.config/aihypercomputer/${1}.env"
  [ -f "${_f}" ] && . "${_f}"
  [ "${AIHC_ENV_OK:-}" = "1" ] || { printf 'Error: environment not initialized. Run Step 1 (Set up your environment variables) first.\n' >&2; return 1; }
}

_aihc_cleanup_buckets() {
  _aihc_require_env "qwen-megatron-gke" || return 1
  local _desc_err="" _cleanup_err=0
  if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" \
    --region="${REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    printf 'Error: cluster "%s" still exists. Keeping Terraform state bucket gs://%s so you can retry gcluster destroy.\n' \
      "${CLUSTER_NAME}" "${BUCKET_NAME}" >&2
    return 1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
      *)
        printf 'Error checking cluster "%s"; keeping Terraform state bucket gs://%s:\n%s\n' \
          "${CLUSTER_NAME}" "${BUCKET_NAME}" "${_desc_err}" >&2
        return 1
        ;;
    esac
  fi
  if [ -n "${CLUSTER_HASH:-}" ]; then
    local _anp_rules _anp_subnets _anp_nets _item
    if _anp_rules="$(gcloud compute firewall-rules list --project="${PROJECT_ID}" \
      --filter="network ~ gke-anp-${CLUSTER_HASH}" --format="value(name)" 2>&1)"; then
      _anp_rules="$(printf '%s\n' "${_anp_rules}" | grep -E '^[a-z]([a-z0-9-]*[a-z0-9])?$' || true)"
      if [ -n "${_anp_rules}" ]; then
        while IFS= read -r _item; do
          [ -n "${_item}" ] || continue
          gcloud compute firewall-rules delete "${_item}" --project="${PROJECT_ID}" --quiet || _cleanup_err=1
        done <<EOF
${_anp_rules}
EOF
      fi
    else
      printf 'Error listing ANP firewall rules for %s:\n%s\n' "${CLUSTER_HASH}" "${_anp_rules}" >&2
      _cleanup_err=1
    fi
    if _anp_subnets="$(gcloud compute networks subnets list --project="${PROJECT_ID}" --regions="${REGION}" \
      --filter="network ~ gke-anp-${CLUSTER_HASH}" --format="value(name)" 2>&1)"; then
      _anp_subnets="$(printf '%s\n' "${_anp_subnets}" | grep -E '^[a-z]([a-z0-9-]*[a-z0-9])?$' || true)"
      if [ -n "${_anp_subnets}" ]; then
        while IFS= read -r _item; do
          [ -n "${_item}" ] || continue
          gcloud compute networks subnets delete "${_item}" --region="${REGION}" --project="${PROJECT_ID}" --quiet || _cleanup_err=1
        done <<EOF
${_anp_subnets}
EOF
      fi
    else
      printf 'Error listing ANP subnets for %s:\n%s\n' "${CLUSTER_HASH}" "${_anp_subnets}" >&2
      _cleanup_err=1
    fi
    if _anp_nets="$(gcloud compute networks list --project="${PROJECT_ID}" \
      --filter="name ~ gke-anp-${CLUSTER_HASH}" --format="value(name)" 2>&1)"; then
      _anp_nets="$(printf '%s\n' "${_anp_nets}" | grep -E '^[a-z]([a-z0-9-]*[a-z0-9])?$' || true)"
      if [ -n "${_anp_nets}" ]; then
        while IFS= read -r _item; do
          [ -n "${_item}" ] || continue
          gcloud compute networks delete "${_item}" --project="${PROJECT_ID}" --quiet || _cleanup_err=1
        done <<EOF
${_anp_nets}
EOF
      fi
    else
      printf 'Error listing ANP networks for %s:\n%s\n' "${CLUSTER_HASH}" "${_anp_nets}" >&2
      _cleanup_err=1
    fi
  fi
  local _ctk_bucket
  for _ctk_bucket in "${TRAINING_BUCKET:-}" "${CHECKPOINT_BUCKET:-}"; do
    [ -n "${_ctk_bucket}" ] || continue
    if _desc_err="$(gcloud storage buckets describe "gs://${_ctk_bucket}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
      gcloud storage rm --recursive "gs://${_ctk_bucket}" || _cleanup_err=1
    else
      case "${_desc_err}" in
        *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
        *) printf 'Error checking bucket gs://%s:\n%s\n' "${_ctk_bucket}" "${_desc_err}" >&2; _cleanup_err=1 ;;
      esac
    fi
  done
  if [ "${_cleanup_err}" -ne 0 ]; then
    printf 'Error: earlier cleanup step failed; keeping Terraform state bucket gs://%s so you can inspect and retry.\n' "${BUCKET_NAME}" >&2
    return 1
  fi
  if _desc_err="$(gcloud storage buckets describe "gs://${BUCKET_NAME}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
    gcloud storage rm --recursive "gs://${BUCKET_NAME}" || _cleanup_err=1
  else
    case "${_desc_err}" in
      *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*) ;;
      *) printf 'Error checking bucket gs://%s:\n%s\n' "${BUCKET_NAME}" "${_desc_err}" >&2; _cleanup_err=1 ;;
    esac
  fi
  [ "${_cleanup_err}" -eq 0 ] || return 1
  rm -f "${HOME}/.config/aihypercomputer/qwen-megatron-gke.env"
}

_aihc_cleanup_buckets
# [END hypercomputer_gpu_train_qwen_megatron_gke_tf_bucket_cleanup]
bucket_rc=$?
[ "${bucket_rc}" -eq 0 ] || exit "${bucket_rc}"

rm -rf cluster-toolkit pretrain_run1_node0.log pretrain_run1_node1.log
echo "Cleanup completed."
