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

# Clone llm-d to a temp dir; only needed to resolve the router Helm chart coordinates and the base router values
LLM_D_DIR="$(mktemp -d)"
trap 'rm -rf "${LLM_D_DIR}"' EXIT

echo "[$(date)] ==================== Cloning llm-d v1.0.0... ===================="
git clone --branch v1.0.0 https://github.com/llm-d/llm-d.git "${LLM_D_DIR}/llm-d"
export REPO_ROOT="${LLM_D_DIR}/llm-d"
# Defines ROUTER_STANDALONE_CHART and ROUTER_CHART_VERSION
# shellcheck source=/dev/null
source "${REPO_ROOT}/guides/env.sh"

echo "[$(date)] ==================== Creating namespace ${NAMESPACE} and Hugging Face secret... ===================="
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_secret_create]
kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic "${RUN_NAME}-hf-secret" \
  --namespace "${NAMESPACE}" \
  --from-literal="hf_api_token=${HF_TOKEN}" \
  --dry-run=client -o yaml | kubectl apply -f -
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_secret_create]

echo "[$(date)] ==================== Installing the llm-d router (${RUN_NAME})... ===================="
if helm status "${RUN_NAME}" -n "${NAMESPACE}" >/dev/null 2>&1; then
  echo "Helm release ${RUN_NAME} already exists in namespace ${NAMESPACE}."
else
  # [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_router_install]
  helm install "${RUN_NAME}" "${ROUTER_STANDALONE_CHART}" \
    -n "${NAMESPACE}" \
    --version "${ROUTER_CHART_VERSION}" \
    -f "${REPO_ROOT}/guides/recipes/router/base.values.yaml" \
    -f router-values.yaml \
    --set router.modelServers.matchLabels.run="${RUN_NAME}" \
    --wait
  # [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_router_install]
fi

echo "Verifying the llm-d router..."
if ! kubectl wait --for=condition=Ready --timeout=300s pod \
    -l llm-d-router-standalone="${RUN_NAME}-epp" -n "${NAMESPACE}"; then
  echo "Error: llm-d router pod is not Ready." >&2
  kubectl describe pod -l llm-d-router-standalone="${RUN_NAME}-epp" -n "${NAMESPACE}" >&2 || true
  exit 1
fi
# [START hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_router_verify]
kubectl get pods -n "${NAMESPACE}" -l llm-d-router-standalone="${RUN_NAME}-epp"
kubectl get svc "${RUN_NAME}-epp" -n "${NAMESPACE}"
# [END hypercomputer_tpu_infer_qwen3_coder_30b_llm_d_router_verify]

echo "[$(date)] ==================== llm-d router is Ready ===================="
