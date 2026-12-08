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

# Assumes the GKE A4X cluster and node pool have already been provisioned
# using the Cluster Toolkit gke-a4x blueprint or the GKE A4X creation guide.

echo "Fetching credentials for cluster ${CLUSTER_NAME}..."
# [START hypercomputer_gpu_train_ray_verl_a4x_get_creds]
gcloud container clusters get-credentials "${CLUSTER_NAME}" \
  --location="${CONTROL_PLANE_REGION}" \
  --project="${PROJECT_ID}"
# [END hypercomputer_gpu_train_ray_verl_a4x_get_creds]

echo "Verifying that the cluster exposes RDMA NICs through DRA..."
# [START hypercomputer_gpu_train_ray_verl_a4x_verify_deviceclasses]
kubectl get deviceclasses
# [END hypercomputer_gpu_train_ray_verl_a4x_verify_deviceclasses]

if ! kubectl get deviceclasses -o name | grep -q "mrdma.google.com"; then
  echo "Error: Expected DeviceClass 'mrdma.google.com' not found." >&2
  exit 1
fi

echo "Verifying that A4X (nvidia-gb200) nodes are present..."
# [START hypercomputer_gpu_train_ray_verl_a4x_verify_nodes]
kubectl get nodes -l cloud.google.com/gke-accelerator=nvidia-gb200
# [END hypercomputer_gpu_train_ray_verl_a4x_verify_nodes]

NODE_COUNT=$(kubectl get nodes -l cloud.google.com/gke-accelerator=nvidia-gb200 --no-headers | wc -l)
if [ "${NODE_COUNT}" -lt "${NUM_GPU_NODES}" ]; then
  echo "Error: Found ${NODE_COUNT} nvidia-gb200 nodes, expected at least ${NUM_GPU_NODES}." >&2
  exit 1
fi

echo "Installing gIB NCCL RDMA plugin (A4X variant)..."
# [START hypercomputer_gpu_train_ray_verl_a4x_install_nccl]
kubectl apply -f https://raw.githubusercontent.com/GoogleCloudPlatform/container-engine-accelerators/master/gpudirect-rdma/nccl-rdma-installer-a4x.yaml
# [END hypercomputer_gpu_train_ray_verl_a4x_install_nccl]

echo "Installing NVIDIA DRA driver for ComputeDomain (IMEX)..."
# [START hypercomputer_gpu_train_ray_verl_a4x_install_nvidia_dra]
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia && helm repo update
kubectl create namespace nvidia-dra-driver-gpu --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f - <<EOF
apiVersion: v1
kind: ResourceQuota
metadata:
  name: nvidia-dra-driver-gpu-quota
  namespace: nvidia-dra-driver-gpu
spec:
  hard:
    pods: "$((2 * NUM_GPU_NODES + 1))"
  scopeSelector:
    matchExpressions:
    - operator: In
      scopeName: PriorityClass
      values:
      - system-node-critical
      - system-cluster-critical
EOF
helm upgrade --install nvidia-dra-driver-gpu nvidia/nvidia-dra-driver-gpu \
  --version=25.3.1 --namespace nvidia-dra-driver-gpu \
  --set nvidiaDriverRoot=/home/kubernetes/bin/nvidia \
  --set resources.gpus.enabled=false \
  --set kubeletPlugin.tolerations[0].key=nvidia.com/gpu \
  --set kubeletPlugin.tolerations[0].operator=Exists \
  --set kubeletPlugin.tolerations[1].key=kubernetes.io/arch \
  --set kubeletPlugin.tolerations[1].operator=Exists
# [END hypercomputer_gpu_train_ray_verl_a4x_install_nvidia_dra]

echo "Waiting for NVIDIA DRA driver pods to become Ready..."
kubectl wait --for=condition=ready pod \
  -l app.kubernetes.io/instance=nvidia-dra-driver-gpu \
  -n nvidia-dra-driver-gpu \
  --timeout=600s

echo "Installing KubeRay operator scoped to namespace ${NAMESPACE}..."
# [START hypercomputer_gpu_train_ray_verl_a4x_install_kuberay]
kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -
helm repo add kuberay https://ray-project.github.io/kuberay-helm/ && helm repo update
helm upgrade --install kuberay-operator kuberay/kuberay-operator \
  --namespace "${NAMESPACE}" \
  --set singleNamespaceInstall=true --set "watchNamespace={${NAMESPACE}}"
# [END hypercomputer_gpu_train_ray_verl_a4x_install_kuberay]

echo "Waiting for KubeRay operator to become Ready..."
kubectl rollout status deployment/kuberay-operator -n "${NAMESPACE}" --timeout=300s

echo "A4X cluster setup complete."
