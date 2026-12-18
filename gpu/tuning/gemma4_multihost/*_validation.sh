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

set -euo pipefail

declare -r JOB_NAME="finetune-jobset-workers-0"

echo "Waiting for JobSet to create Job ${JOB_NAME}..."
JOB_CREATED=false
for attempt in $(seq 1 60); do
    if kubectl get job "${JOB_NAME}" &>/dev/null; then
        JOB_CREATED=true
        break
    fi
    echo "Job not found yet (attempt ${attempt}/60), retrying in 5 seconds..."
    sleep 5
done
if [[ "${JOB_CREATED}" != "true" ]]; then
    echo "Validation Failed! Job ${JOB_NAME} was not created within 300s." >&2
    exit 1
fi

echo "Waiting for Job ${JOB_NAME} to complete..."
WAIT_TIMEOUT_SECONDS=14400
WAIT_START_SECONDS="${SECONDS}"
JOB_COMPLETED=false
while true; do
    if [[ "$(kubectl get job "${JOB_NAME}" -o jsonpath='{.status.conditions[?(@.type=="Complete")].status}' 2>/dev/null || true)" == "True" ]]; then
        JOB_COMPLETED=true
        break
    fi
    if [[ "$(kubectl get job "${JOB_NAME}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)" == "True" ]]; then
        echo "Validation Failed! Job ${JOB_NAME} entered Failed state." >&2
        break
    fi
    if (( SECONDS - WAIT_START_SECONDS >= WAIT_TIMEOUT_SECONDS )); then
        echo "Validation Failed! Timed out after ${WAIT_TIMEOUT_SECONDS}s waiting for Job ${JOB_NAME}." >&2
        break
    fi
    sleep 30
done
if [[ "${JOB_COMPLETED}" != "true" ]]; then
    echo "Fetching status and logs..."
    kubectl describe job "${JOB_NAME}" || true
    kubectl describe pods -l "job-name=${JOB_NAME}" || true
    kubectl logs -l "job-name=${JOB_NAME}" --prefix=true --tail=200 || true
    exit 1
fi

echo "Job completed. Fetching full logs for verification..."
declare -r LOG_FILE="$(mktemp)"
trap 'rm -f "${LOG_FILE}"' EXIT
kubectl logs -l "job-name=${JOB_NAME}" --tail=-1 --prefix=true > "${LOG_FILE}"

if ! grep -q "Training finished." "${LOG_FILE}"; then
    echo "Validation Failed! Could not find 'Training finished.' in logs."
    exit 1
fi

if ! grep -q "Saving final model to" "${LOG_FILE}"; then
    echo "Validation Failed! Could not find 'Saving final model to' in logs."
    exit 1
fi

echo "Validation Succeeded!"
