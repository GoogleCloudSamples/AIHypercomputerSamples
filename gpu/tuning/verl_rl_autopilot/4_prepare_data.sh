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

_aihc_require_env() {
  local slug="$1"
  local env_file="${HOME}/.config/aihypercomputer/${slug}.env"
  if [ "${AIHC_ENV_OK:-}" != "1" ] && [ -f "${env_file}" ]; then
    # shellcheck disable=SC1090
    . "${env_file}"
  fi
  if [ "${AIHC_ENV_OK:-}" != "1" ]; then
    printf 'Error: environment not initialized. Run Step 1 (Prepare your environment) first.\n' >&2
    return 1
  fi
}

_aihc_require_env "pt-cuj-008-autopilot"

if [[ "${CONTROL_PLANE_REGION:-}" == "europe-north1" ]]; then
  sed -i "s/machine-family: c3/machine-family: c2/g" data-prep-job.yaml
fi

# Apply Data Prep Job (delete existing Job first so reruns are idempotent)
echo "Applying Data Prep Job..."
# [START hypercomputer_gpu_train_ray_verl_auto_run_data_prep]
kubectl delete job data-prep-job -n "${NAMESPACE}" --ignore-not-found=true
kubectl wait --for=delete job/data-prep-job -n "${NAMESPACE}" --timeout=60s 2>/dev/null || true
envsubst '${NAMESPACE} ${KSA_NAME}' < "data-prep-job.yaml" | kubectl apply -f -
# [END hypercomputer_gpu_train_ray_verl_auto_run_data_prep]

echo "Job submitted. You can monitor it with:"
echo "  kubectl get jobs -n ${NAMESPACE} data-prep-job"
echo "  kubectl logs -n ${NAMESPACE} -l job-name=data-prep-job -f"
echo ""
echo "Waiting for job to complete (or fail fast)..."
JOB_DEADLINE=$((SECONDS + 3600))
while true; do
  COMPLETE_STATUS="$(kubectl get job data-prep-job -n "${NAMESPACE}" -o jsonpath='{.status.conditions[?(@.type=="Complete")].status}' 2>/dev/null || true)"
  FAILED_STATUS="$(kubectl get job data-prep-job -n "${NAMESPACE}" -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)"
  if [ "${COMPLETE_STATUS}" = "True" ]; then
    break
  fi
  if [ "${FAILED_STATUS}" = "True" ]; then
    echo "Error: data-prep-job failed." >&2
    kubectl describe job data-prep-job -n "${NAMESPACE}" >&2 || true
    kubectl logs -n "${NAMESPACE}" -l job-name=data-prep-job --tail=100 >&2 || true
    exit 1
  fi
  if [ "${SECONDS}" -ge "${JOB_DEADLINE}" ]; then
    echo "Error: Timed out after 3600s waiting for data-prep-job." >&2
    kubectl describe job data-prep-job -n "${NAMESPACE}" >&2 || true
    kubectl get pods -n "${NAMESPACE}" -l job-name=data-prep-job >&2 || true
    exit 1
  fi
  sleep 10
done

echo "Data preparation job finished successfully."
