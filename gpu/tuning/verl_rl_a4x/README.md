# Fine-tune Qwen3.8-27B on an A4X GKE cluster

This code sample is intended for AI/ML engineers and demonstrates how to run distributed reinforcement learning (RL) with verl for Qwen3.8-27B on a Google Kubernetes Engine (GKE) cluster with A4X (NVIDIA GB200) virtual machines (VMs).

Note: This sample doesn't demonstrate how to create a custom dataset or serve the model in production.

This sample configures a GKE cluster provisioned with Cluster Toolkit (`gke-a4x` blueprint) to run a Group Relative Policy Optimization (GRPO) training workload with verl (`v0.9.1`), Fully Sharded Data Parallel (FSDP2), and vLLM rollouts across 4 Arm-based (`aarch64`) A4X GPU nodes (16 NVIDIA GB200 GPUs). It installs the A4X gIB NCCL plugin, the NVIDIA Dynamic Resource Allocation (DRA) driver for Multi-Node NVLink Internode Memory Exchange (IMEX) channels, and the KubeRay operator, mounts a Cloud Storage bucket across all pods using Cloud Storage FUSE, allocates Remote Direct Memory Access (RDMA) network interfaces through GKE managed Dynamic Resource Allocation for Networking (DRANET), and submits the GRPO job on the Ray head pod. The sample includes the following files:

* `0_env.sh`: Configures starting environment variables, including the project ID, region, zone, cluster name, reservation, Hugging Face token, container image, and verl version.
* `1_setup_cluster.sh`: Fetches cluster credentials, verifies DRA device classes and A4X nodes, and installs the A4X NCCL RDMA plugin, the NVIDIA DRA driver, and the KubeRay operator.
* `2_setup_storage.sh`: Creates the Cloud Storage bucket, Kubernetes service account with Workload Identity binding, Hugging Face secret, and Cloud Storage FUSE persistent volume resources.
* `3_prepare_data.sh`: Clones verl `v0.9.1`, preprocesses the GSM8K dataset, downloads `Qwen/Qwen3.8-27B`, and uploads the repository, model weights, and dataset to Cloud Storage.
* `4_deploy_workload.sh`: Applies the RDMA `ResourceClaimTemplate`, NVIDIA `ComputeDomain`, and A4X `RayCluster` manifests, and waits for all Ray pods to become ready.
* `5_run_job.sh`: Copies `runtime-env.yaml` to the Ray head pod, submits the GRPO training job, and streams job logs until completion.
* `*_validation.sh`: Inspects Ray head and job logs for Multi-Node NVLink transport and verifies that model checkpoints were written to Cloud Storage.
* `cleanup.sh`: Deletes the Ray cluster, `ComputeDomain`, `ResourceClaimTemplate`, Cloud Storage FUSE resources, Cloud Storage bucket, GKE cluster, and local temporary directories.
* `compute-domain-a4x.yaml`: Defines the RDMA `ResourceClaimTemplate` (`mrdma.google.com`) and the NVIDIA `ComputeDomain` for Multi-Node NVLink IMEX channels.
* `gcsfuse-storage.yaml`: Defines the `PersistentVolume` and `PersistentVolumeClaim` backed by Cloud Storage FUSE.
* `ray-cluster-a4x.yaml`: Configures the A4X `RayCluster` with one Arm-based head pod and four 4-GPU worker pods, including `postStart` installation of `TransferQueue`, `transformers`, `flash-linear-attention`, and `fla-core`.
* `runtime-env.yaml`: Defines the Ray runtime environment variables for verl, NCCL, and Hugging Face caching.
* `docs_scripts.sh`: Contains command snippets used only in the tutorial documentation for steps that differ from the automated scripts.
* `metadata.yaml`: Defines sample metadata, such as the expected runtime for automated testing.

For the complete step-by-step tutorial of how to use this sample, see the official Google Cloud documentation: [Fine-tune and scale reinforcement learning with verl on GKE](https://docs.cloud.google.com/kubernetes-engine/docs/tutorials/scaling-rl-verl-gke).

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - GKE cluster
  - Compute Engine A4X GPU VMs (`a4x-highgpu-4g`)
  - Persistent disks
  - Cloud Storage buckets

  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* Quota and an active Compute Engine capacity reservation (`RESERVATION`) for 4 `a4x-highgpu-4g` VMs (16 NVIDIA GB200 GPUs across 4 nodes) in your chosen zone.
* A GKE A4X cluster provisioned with the Cluster Toolkit `gke-a4x` blueprint (with managed DRANET enabled) or created by following the [A4X GKE cluster creation guide](https://docs.cloud.google.com/ai-hypercomputer/docs/create/gke-create-a4x).
* A valid Hugging Face token (`HF_TOKEN`) for downloading the `Qwen/Qwen3.8-27B` model, plus sufficient local disk space (~60 GB) for staging model weights before uploading to Cloud Storage.
* The `gcloud`, `kubectl`, `helm`, `envsubst`, `git`, and `python3` (with `venv` and `pip`) CLI tools installed.
* Identity and Access Management (IAM) permissions on your project to manage GKE clusters (`roles/container.admin`), service accounts (`roles/iam.serviceAccountAdmin` and `roles/iam.serviceAccountUser`), Cloud Storage buckets and Workload Identity bindings (`roles/storage.admin` and `roles/storage.objectUser`), and Virtual Private Cloud (VPC) networks (`roles/compute.networkAdmin` and `roles/compute.securityAdmin`).

## Run the sample

To execute this sample, follow these steps:

1. Provision your A4X GKE cluster using the Cluster Toolkit `gke-a4x` blueprint or the [A4X GKE cluster creation guide](https://docs.cloud.google.com/ai-hypercomputer/docs/create/gke-create-a4x).

2. Open `0_env.sh` and update `CONTROL_PLANE_REGION`, `NODE_ZONE`, `CLUSTER_NAME`, `KSA_NAME`, `GS_BUCKET`, `GPU_TYPE` (`nvidia-gb200`), `MACHINE_TYPE` (`a4x-highgpu-4g`), `RESERVATION`, and `HF_TOKEN`, then source the file:

   ```bash
   source 0_env.sh
   ```

3. Configure cluster credentials and install the A4X NCCL RDMA plugin, NVIDIA DRA driver, and KubeRay operator:

   ```bash
   ./1_setup_cluster.sh
   ```

4. Create the Cloud Storage bucket, Workload Identity service account, Hugging Face secret, and Cloud Storage FUSE persistent volume resources:

   ```bash
   ./2_setup_storage.sh
   ```

5. Clone verl `v0.9.1`, preprocess GSM8K, download `Qwen/Qwen3.8-27B`, and upload all assets to Cloud Storage:

   ```bash
   ./3_prepare_data.sh
   ```

6. Deploy the RDMA `ResourceClaimTemplate`, NVIDIA `ComputeDomain`, and A4X `RayCluster`:

   ```bash
   ./4_deploy_workload.sh
   ```

7. Submit the GRPO training job and stream logs until completion:

   ```bash
   ./5_run_job.sh
   ```

## Verify the results

To verify that the workload ran successfully:

1. Run the validation script to inspect the Ray head logs, check NCCL Multi-Node NVLink output, and verify saved checkpoints in Cloud Storage:

   ```bash
   ./*_validation.sh
   ```

   You should see `Confirmed cross-node NVLink (via P2P/MNNVL) in NCCL logs.` and `Validation Succeeded! verl RL training completed and checkpoints are available in Cloud Storage.`

2. Optionally, inspect the training logs directly on the Ray head pod or list the checkpoint directory in Cloud Storage:

   ```bash
   kubectl exec -n "${NAMESPACE}" "${HEAD_POD}" -c ray-head -- ray job logs "${JOB_ID}" --follow
   gcloud storage ls "gs://${GS_BUCKET}/verl/checkpoints/"
   ```

   Confirm that NCCL logs contain `via P2P/MNNVL`, `critic/score/mean` increases over training steps, and step checkpoints appear under `gs://${GS_BUCKET}/verl/checkpoints/`.

## Clean up

To clean up the resources created by this sample, run the cleanup script:

```bash
./cleanup.sh
```

## Additional resources

* [Fine-tune and scale reinforcement learning with verl on GKE](https://docs.cloud.google.com/kubernetes-engine/docs/tutorials/scaling-rl-verl-gke)
* [Create an A4X GKE cluster](https://docs.cloud.google.com/ai-hypercomputer/docs/create/gke-create-a4x)
* [verl documentation](https://verl.readthedocs.io/)
