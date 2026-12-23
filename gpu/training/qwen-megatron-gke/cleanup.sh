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

# Capture the GKE cluster hash before deletion so externally managed firewall rules
# attached to GKE accelerator network profile (ANP) VPCs (gke-anp-<hash>-*) can be
# detected and cleared before they block node pool or cluster deletion.
cluster_hash=""
cluster_id=$(gcloud container clusters describe "${CLUSTER_NAME}" \
  --location="${REGION}" --project="${PROJECT_ID}" --format="value(id)" 2>/dev/null || true)
if [[ -n "${cluster_id}" ]]; then
  cluster_hash="${cluster_id:0:8}"
fi

echo "Deleting Kubernetes workloads and Cloud Storage FUSE dataset/checkpoint objects..."
# [START hypercomputer_gpu_train_qwen_megatron_gke_workload_cleanup]
# [START_EXCLUDE silent]
if gcloud container clusters get-credentials "${CLUSTER_NAME:?}" --region="${REGION:?}" --project="${PROJECT_ID:?}"; then
# [END_EXCLUDE]
export TRAINING_BUCKET="${TRAINING_BUCKET:-$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-training")].spec.csi.volumeHandle}' 2>/dev/null || true)}"
export CHECKPOINT_BUCKET="${CHECKPOINT_BUCKET:-$(kubectl get pv -o jsonpath='{.items[?(@.spec.storageClassName=="gcsfusecsi-checkpointing")].spec.csi.volumeHandle}' 2>/dev/null || true)}"
kubectl delete jobset -l kueue.x-k8s.io/queue-name=a4 --ignore-not-found
kubectl delete job qwen3-data-prep --ignore-not-found
# [START_EXCLUDE silent]
fi
if [[ -n "${TRAINING_BUCKET:-}" ]]; then
# [END_EXCLUDE]
gcloud storage rm --recursive "gs://${TRAINING_BUCKET:?}/dataset" "gs://${TRAINING_BUCKET:?}/tokenizer" || true
# [START_EXCLUDE silent]
fi
if [[ -n "${CHECKPOINT_BUCKET:-}" ]]; then
# [END_EXCLUDE]
gcloud storage rm --recursive "gs://${CHECKPOINT_BUCKET:?}/qwen3-30b-a3b*" "gs://${CHECKPOINT_BUCKET:?}/data-cache" || true
# [START_EXCLUDE silent]
fi
# [END_EXCLUDE]
# [END hypercomputer_gpu_train_qwen_megatron_gke_workload_cleanup]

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
  (
# [START hypercomputer_gpu_train_qwen_megatron_gke_cluster_cleanup]
(cd cluster-toolkit && ./gcluster destroy "${CLUSTER_NAME:?}" --download-dependencies --robust --auto-approve)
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
      if (cd cluster-toolkit && ./gcluster destroy "${CLUSTER_NAME:?}" --download-dependencies --robust --auto-approve); then
        destroy_ok="true"
        break
      fi
      echo "gcluster destroy retry ${attempt} failed; waiting 15s before retrying..." >&2
      sleep 15
    done
  fi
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

if [[ "${destroy_ok}" != "true" ]] || \
   gcloud container clusters describe "${CLUSTER_NAME}" --location="${REGION}" --project="${PROJECT_ID}" >/dev/null 2>&1 || \
   gcloud compute networks describe "${CLUSTER_NAME}-net-0" --project="${PROJECT_ID}" >/dev/null 2>&1; then
  echo "Error: infrastructure teardown did not complete cleanly; preserving gs://${BUCKET_NAME}." >&2
  exit 1
fi

if gcloud storage buckets describe "gs://${BUCKET_NAME}" --project="${PROJECT_ID}" >/dev/null 2>&1; then
# [START hypercomputer_gpu_train_qwen_megatron_gke_tf_bucket_cleanup]
gcloud storage rm --recursive "gs://${BUCKET_NAME:?}"
# [END hypercomputer_gpu_train_qwen_megatron_gke_tf_bucket_cleanup]
fi

rm -rf cluster-toolkit pretrain_run1_node0.log pretrain_run1_node1.log .run_name
echo "Cleanup completed."
