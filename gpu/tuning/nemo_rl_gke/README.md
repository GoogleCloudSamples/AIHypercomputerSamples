# NeMo RL on GKE

This code sample is intended for AI/ML engineers and demonstrates how to run NeMo reinforcement learning (RL) using a Google Kubernetes Engine (GKE) cluster.

Note: This sample doesn’t demonstrate how to prepare a dataset or serve the model in production.

This sample provisions a GKE cluster with a Ray cluster on top of it to orchestrate the distributed RL workload. It uses GPU-enabled virtual machines (VMs) (for example, A3 Ultra or A4 instances), a Cloud Storage bucket, and a Virtual Private Cloud (VPC) network for communication. The NeMo framework is used within the Ray cluster for model training. The sample includes the following files:

* `0_env.sh`: Configures starting environment variables, such as the project ID, cluster name, and zone.
* `1_create_vpc_network.sh`: Creates the custom VPC network and firewall rules for the cluster.
* `2_create_cluster.sh`: Provisions the GKE cluster with the required machine types and node pools.
* `3_prepare_storage.sh`: Creates a Google Cloud Managed Lustre instance, the firewall rule for Lustre traffic, and the persistent volume and claim that the Ray cluster uses. Managed Lustre can be in a different zone or region than the GPU nodes (set `LUSTRE_ZONE`), for example when Managed Lustre quota isn't available in the compute region.
* `4_deploy_ray_cluster.sh`: Deploys the Ray cluster custom resources on GKE.
* `5_launch_job.sh`: Submits the NeMo RL job to the Ray cluster.
* `6_monitor_job.sh`: Tails the logs and monitors the status of the running job.
* `*_validation.sh`: Validates that the RL workload ran successfully.
* `cleanup.sh`: Deletes the GKE cluster, Ray cluster, and all created network/storage resources.
* `docs_snippets.sh`: Contains command snippets used only in the tutorial documentation for steps that differ from the automated scripts.
* `metadata.yaml`: Defines sample metadata, such as the expected runtime for automated testing.

For the complete step-by-step tutorial of how to use this sample, see the official Google Cloud documentation: [Fine-tune and scale reinforcement learning with NVIDIA NeMo RL on GKE](https://docs.cloud.google.com/kubernetes-engine/docs/tutorials/nemo-rl-gke).

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - GKE cluster and GPU VMs
  - Managed Lustre, persistent disks, and Cloud Storage buckets
  - Cloud NAT and VPC network resources
  
  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* Quota and an active Compute Engine reservation (`RESERVATION`) for A4 VMs (`a4-highgpu-8g`, 8 NVIDIA B200 GPUs per node) or A3 Ultra VMs (`a3-ultragpu-8g`, 8 NVIDIA H200 GPUs per node), `n2-highmem-16` CPU VMs, and Managed Lustre capacity (at least 18,000 GiB) in the zone that you set as `LUSTRE_ZONE`. This zone can be in a different region than the GPU nodes; the nodes reach Managed Lustre through the same VPC network, with higher latency than in the same region.
* A valid Hugging Face token (`HF_TOKEN`) with access to the `google/gemma-3-27b-it` model, and a Weights & Biases API key (`WANDB_API_KEY`).
* The `gcloud`, `kubectl`, `helm`, `git`, and `envsubst` CLI tools installed (`4_deploy_ray_cluster.sh` also installs the `kubectl ray` plugin).
* Identity and Access Management (IAM) permissions to create VPC networks and peering connections, GKE clusters and node pools, and Managed Lustre instances.

## Run the sample

To execute this sample, follow these steps:

1. Open `0_env.sh` and update the `CONTROL_PLANE_REGION`, `NODE_ZONE`, `LUSTRE_ZONE`, `RESERVATION`, `HF_TOKEN`, and `WANDB_API_KEY` variables.
   
   ```bash
   source 0_env.sh
   ```

2. Run `./1_create_vpc_network.sh`:
   
   ```bash
   ./1_create_vpc_network.sh
   ```

3. Run `./2_create_cluster.sh`:
   
   ```bash
   ./2_create_cluster.sh
   ```

4. Run `./3_prepare_storage.sh`:
   
   ```bash
   ./3_prepare_storage.sh
   ```

5. Run `./4_deploy_ray_cluster.sh`:
   
   ```bash
   ./4_deploy_ray_cluster.sh
   ```

6. Run `./5_launch_job.sh`:
   
   ```bash
   ./5_launch_job.sh
   ```

7. Run `./6_monitor_job.sh`:
   
   ```bash
   ./6_monitor_job.sh
   ```

## Verify the results

To verify that the workload ran successfully:

1. Run the validation script to check the output logs:

   ```bash
   ./*_validation.sh
   ```

2. You should see an output indicating validation passed.

## Clean up

To clean up the resources created by this sample, run the cleanup script:

```bash
./cleanup.sh
```
  
## Additional resources
  
* [Fine-tune and scale reinforcement learning with NVIDIA NeMo RL on GKE](https://docs.cloud.google.com/kubernetes-engine/docs/tutorials/nemo-rl-gke)