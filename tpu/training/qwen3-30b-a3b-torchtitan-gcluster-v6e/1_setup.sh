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

echo "[$(date)] ==================== Checking local tools... ===================="
for tool in gcloud kubectl gke-gcloud-auth-plugin git curl tar; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "Error: required tool '${tool}' is not installed or not in PATH." >&2
    exit 1
  fi
done

if [ -z "${HF_TOKEN:-}" ] || [ "${HF_TOKEN}" = "YOUR_HF_TOKEN" ]; then
  echo "Error: HF_TOKEN is not set." >&2
  exit 1
fi

if [ "${USE_FLEX_START:-false}" != "true" ] && [ "${USE_SPOT:-false}" != "true" ] && \
   [ -n "${RESERVATION_NAME:-}" ] && [ "${RESERVATION_NAME}" != "none" ] && \
   [[ "${RESERVATION_NAME}" != YOUR_* && "${RESERVATION_NAME}" != */* ]]; then
  echo "[$(date)] ==================== Verifying reservation ${RESERVATION_NAME}... ===================="
  gcloud compute reservations describe "${RESERVATION_NAME}" --zone="${ZONE:?}" --project="${PROJECT_ID:?}" >/dev/null
fi

echo "[$(date)] ==================== Installing Cluster Toolkit... ===================="
# Download and extract the prebuilt Cluster Toolkit bundle for this OS and CPU
# architecture into the sample directory.
OS=$(uname -s | tr '[:upper:]' '[:lower:]')
case "${OS}" in
  darwin) OS="mac" ;;
esac
ARCH=$(uname -m)
case "${ARCH}" in
  x86_64) ARCH="amd64" ;;
  arm64|aarch64) ARCH="arm64" ;;
esac
curl -fsSL "https://github.com/GoogleCloudPlatform/cluster-toolkit/releases/download/v${CTK_VERSION:?}/gcluster_bundle_${OS}_${ARCH}.tgz" \
  | tar -xz
./gcluster --version

echo "[$(date)] ==================== Cluster Toolkit is installed ===================="
