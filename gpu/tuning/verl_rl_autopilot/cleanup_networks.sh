#!/bin/bash

# Copyright 2026 Google LLC. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

# Reload persisted non-secret environment only when required variables are not already exported
# (never load the repo's placeholder 0_env.sh template, which overwrites exported variables).
ENV_FILE="${HOME}/.config/aihypercomputer/verl-rl-autopilot.env"
if [ -z "${CLUSTER_NAME:-}" ] || [ -z "${CONTROL_PLANE_REGION:-}" ] || [ -z "${PROJECT_ID:-}" ]; then
    if [ -f "${ENV_FILE}" ]; then
        # shellcheck disable=SC1090
        . "${ENV_FILE}"
    fi
fi

export PROJECT_ID="${PROJECT_ID:-$(gcloud config get project 2>/dev/null || true)}"

for _var in PROJECT_ID CLUSTER_NAME CONTROL_PLANE_REGION; do
    _val="$(printenv "${_var}" 2>/dev/null || true)"
    case "${_val}" in
        ""|YOUR_*)
            echo "Error: ${_var} is empty or still uses an unreplaced placeholder. Run Step 1 first." >&2
            exit 1
            ;;
    esac
done

echo "=== Starting Network Cleanup for Cluster: ${CLUSTER_NAME} in ${CONTROL_PLANE_REGION} ==="

# 1. Get Cluster Hash (scoped strictly to this cluster to protect concurrent clusters)
if [ -z "${HASH:-}" ]; then
    echo "Retrieving cluster hash for ${CLUSTER_NAME}..."
    if _desc_err="$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" 2>&1 >/dev/null)"; then
        POD_RANGE="$(gcloud container clusters describe "${CLUSTER_NAME}" --location="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --format="value(ipAllocationPolicy.clusterSecondaryRangeName)")"
        HASH="${POD_RANGE##*-}"
        echo "Found cluster hash: ${HASH}"
    else
        case "${_desc_err}" in
            *404*|*NOT_FOUND*|*"not found"*|*"Not found"*|*"does not exist"*)
                echo "Warning: Cluster ${CLUSTER_NAME} is not found or already deleted, and HASH is not provided."
                ;;
            *)
                printf 'Error checking cluster %s:\n%s\n' "${CLUSTER_NAME}" "${_desc_err}" >&2
                exit 1
                ;;
        esac
        if [ -t 0 ]; then
            echo "If you know the cluster hash (e.g. 4dbafcbf), enter it now, or press Enter to skip:"
            read -r HASH || true
        fi
        if [ -z "${HASH:-}" ]; then
            echo "No cluster hash available to identify cluster-specific ANP networks. Skipping network cleanup to protect other clusters."
            exit 0
        fi
    fi
else
    echo "Using provided cluster hash: ${HASH}"
fi

# Validate hash format to prevent overly broad regex matching
if ! [[ "${HASH}" =~ ^[a-z0-9]{6,}$ ]]; then
    echo "Error: Invalid cluster hash '${HASH}'. Refusing to match networks broadly." >&2
    exit 1
fi

# 2. Find Networks specifically matching this cluster hash (anchored regex)
echo "Finding networks with hash ${HASH}..."
NETWORKS=$(gcloud compute networks list --project="${PROJECT_ID}" --filter="name~^gke-anp-${HASH}(-|$)" --format="value(name)")

if [ -z "${NETWORKS}" ]; then
    echo "No networks found for hash ${HASH}. Clean up might be already complete."
    exit 0
fi

echo "Found cluster-specific networks:"
echo "${NETWORKS}"

# 3. Find and Delete Firewall Rules matching this cluster hash or its exact networks
echo "Checking for firewall rules matching hash ${HASH}..."
FIREWALLS=$(gcloud compute firewall-rules list --project="${PROJECT_ID}" --filter="name~^gke-anp-${HASH}(-|$)" --format="value(name)")
if [ -n "${FIREWALLS}" ]; then
    echo "Deleting firewall rules..."
    for FW in ${FIREWALLS}; do
        gcloud compute firewall-rules delete "${FW}" --project="${PROJECT_ID}" --quiet || true
    done
else
    echo "No firewall rules found."
fi

# 4. Find and Delete Subnets belonging to each exact network (with retries for NIC detachment)
echo "Checking for subnetworks in region ${CONTROL_PLANE_REGION}..."
for NET in ${NETWORKS}; do
    SUBNETS=$(gcloud compute networks subnets list --project="${PROJECT_ID}" --regions="${CONTROL_PLANE_REGION}" --filter="network~/${NET}$" --format="value(name)" 2>/dev/null || true)
    if [ -n "${SUBNETS}" ]; then
        echo "Deleting subnetworks for ${NET} in ${CONTROL_PLANE_REGION}:"
        echo "${SUBNETS}"
        for SUB in ${SUBNETS}; do
            for retry in 1 2 3 4 5; do
                if gcloud compute networks subnets delete "${SUB}" --region="${CONTROL_PLANE_REGION}" --project="${PROJECT_ID}" --quiet 2>/dev/null; then
                    break
                fi
                echo "Subnet ${SUB} busy (waiting for NIC detach), retrying in 5s (attempt ${retry}/5)..."
                sleep 5
            done
        done
    else
        echo "No subnetworks found for ${NET}."
    fi
done

# 5. Delete Networks matching this cluster hash (with retries)
echo "Deleting networks for hash ${HASH}..."
for NET in ${NETWORKS}; do
    echo "Deleting network ${NET}..."
    for retry in 1 2 3 4 5; do
        if gcloud compute networks delete "${NET}" --project="${PROJECT_ID}" --quiet 2>/dev/null; then
            break
        fi
        echo "Network ${NET} busy, retrying in 5s (attempt ${retry}/5)..."
        sleep 5
    done
done

echo "=== Network Cleanup Complete ==="
