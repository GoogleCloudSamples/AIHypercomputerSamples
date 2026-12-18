#!/bin/bash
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

set -euo pipefail

CLEANUP_RC=0

echo "[$(date)] ==================== Deleting TPU instance (${TPU_NAME}) ===================="
INSTANCE_DELETED=false
for ((delete_attempt=1; delete_attempt<=5; delete_attempt++)); do
    DELETE_OUTPUT=""
    if DELETE_OUTPUT=$(exec 2>&1;
# [START hypercomputer_tpu_tune_llama_rl_cleanup]
gcloud compute instances delete "${TPU_NAME}" --zone="${ZONE}" --project="${PROJECT}" --quiet
# [END hypercomputer_tpu_tune_llama_rl_cleanup]
    ); then
        if [[ -n "${DELETE_OUTPUT}" ]]; then
            echo "${DELETE_OUTPUT}"
        fi
        echo "TPU instance '${TPU_NAME}' deleted."
        INSTANCE_DELETED=true
        break
    fi
    echo "${DELETE_OUTPUT}" >&2
    if grep -qiE 'not[_ ]?found|code=404|does not exist' <<< "${DELETE_OUTPUT}"; then
        echo "TPU instance '${TPU_NAME}' already deleted or not found."
        INSTANCE_DELETED=true
        break
    fi
    echo "  Failed to delete TPU instance '${TPU_NAME}' (attempt ${delete_attempt}/5)." >&2
    if [[ "${delete_attempt}" -lt 5 ]]; then
        echo "  Retrying in 30s..." >&2
        sleep 30
    fi
done

if [[ "${INSTANCE_DELETED}" != "true" ]]; then
    echo "ERROR: failed to delete TPU instance '${TPU_NAME}' after 5 attempts." >&2
    CLEANUP_RC=1
fi

if [[ "${CLEANUP_RC}" -ne 0 ]]; then
    echo "[$(date)] ==================== Cleanup failed (exit code ${CLEANUP_RC}) ====================" >&2
    exit "${CLEANUP_RC}"
fi

echo "[$(date)] ==================== Cleanup completed successfully ===================="
