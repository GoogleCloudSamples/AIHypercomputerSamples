# Pre-train Qwen3-30B-A3B on a TPU v6e GKE cluster

This code sample is intended for AI/ML engineers and demonstrates how to pre-train the Qwen3-30B-A3B Mixture-of-Experts (MoE) model from randomly initialized weights on a Google Kubernetes Engine (GKE) cluster with a Cloud TPU v6e (Trillium) `4x4` slice, using TorchTitan and Cluster Toolkit.

Note: This sample doesn't demonstrate fine-tuning, checkpointing, serving the model in a production environment, or configuring Virtual Private Cloud (VPC) networks manually outside Cluster Toolkit.

The scripts in this directory deploy the infrastructure and run the pre-training workload on AI Hypercomputer. The sample uses Cluster Toolkit (`gcluster` `v1.110.0`) to provision a GKE cluster with 4 `ct6e-standard-4t` nodes that form one `v6e-16` slice (16 TPU v6e chips) from a specific reservation, with Kueue (including pre-created queues), JobSet, and Cloud Storage FUSE enabled. It builds a TorchTitan container image (tag `torch-tpu-v0.2.0`, TorchTPU `0.2.0`, PyTorch `2.15.0`) with Cloud Build, uploads the `Qwen/Qwen3-30B-A3B` tokenizer to Cloud Storage, and submits a `gcluster job submit` JobSet that runs `torchrun` across all 4 TPU VMs. The job uses the `qwen3_moe_30b_fsdp_only_full_ac_benchmark` configuration with Pallas grouped expert matrix multiplication kernels, SimpleFSDP (ZeRO-3), full activation rematerialization, XLA layer scan, and BF16 parameters, gradients, and optimizer states (`--training.dtype=bfloat16`) to train for 30 steps on the `allenai/c4` dataset streamed from Hugging Face, with 393,216 global tokens per step. The sample includes the following files:

* `0_env.sh`: Configures the starting environment variables, such as the project ID, region, zone, cluster name, TPU v6e reservation, Cloud Storage buckets, Artifact Registry repository, and Hugging Face token.
* `1_setup.sh`: Checks the required local tools and the `HF_TOKEN` variable, and downloads the Cluster Toolkit `gcluster` bundle.
* `2_build_image.sh`: Creates the Artifact Registry repository, clones TorchTitan at tag `torch-tpu-v0.2.0`, and builds and pushes the training image using Cloud Build.
* `3_setup_cluster.sh`: Creates the Terraform state and output buckets, deploys the TPU v6e GKE cluster with Cloud Storage FUSE and the Kueue queues using Cluster Toolkit, grants the Kubernetes and node pool service accounts access to the output bucket, and waits for all 4 TPU nodes to be ready.
* `4_train_model.sh`: Uploads the Qwen3 tokenizer to Cloud Storage, configures the TPU v6e training overrides, submits the 30-step pre-training job, and waits for it to complete.
* `5_monitor_training.sh`: Shows the JobSet, workload, and Pod status, reads the training step metrics from Cloud Logging, and lists the training outputs in Cloud Storage.
* `*_validation.sh`: Verifies that the JobSet and all 4 Pods succeeded, training reached step 30 without NaN or Inf losses, the loss decreased, the `[mfu_benchmark]` summary was logged, and `torchtitan_config.json` and TensorBoard event files exist in Cloud Storage.
* `cleanup.sh`: Deletes the JobSet and Kueue resources, destroys the cluster using Cluster Toolkit, removes dangling network resources, verifies that the cluster, network, and Cloud NAT IP addresses are deleted, checks the reservation usage, and deletes the buckets, the Artifact Registry repository, and local files.
* `docs_snippets.sh`: Contains command snippets used only in the tutorial documentation for steps that differ from the automated scripts, such as authentication, installing Cluster Toolkit in your working directory (`WORK_DIR`), and streaming job logs.
* `metadata.yaml`: Defines sample metadata, such as the expected runtime for automated testing.

For the complete step-by-step tutorial of how to use this sample, see the official Google Cloud documentation: Pretrain the Qwen3-30B-A3B MoE model with TorchTitan on TPU v6e.

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - GKE cluster
  - Cloud TPU: 4 `ct6e-standard-4t` nodes (one `v6e-16` slice with 16 TPU v6e chips in a `4x4` topology)
  - Compute Engine virtual machines (VMs) for the GKE system node pool, and Cloud NAT with two static external IP addresses
  - Cloud Storage buckets for Terraform state, the tokenizer, and training outputs using Cloud Storage FUSE
  - Artifact Registry repository for the training image
  - Cloud Build for building the training image

  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* A Cloud TPU v6e reservation (`RESERVATION_NAME`) with capacity for one `v6e-16` slice (4 `ct6e-standard-4t` VMs, 16 TPU v6e chips) in your chosen zone.
* At least two available In-use regional external IPv4 addresses in your chosen region for the cluster's Cloud NAT gateway.
* A Hugging Face access token (`HF_TOKEN`) with Read permission, used to download the `Qwen/Qwen3-30B-A3B` tokenizer and stream the `allenai/c4` dataset.
* The following CLI tools installed on your workstation: `gcloud`, `kubectl`, `gke-gcloud-auth-plugin`, `git`, `curl`, and `tar`. `1_setup.sh` downloads Cluster Toolkit `gcluster`, and `3_setup_cluster.sh` downloads Terraform automatically using `--download-dependencies`.
* The following Google Cloud APIs enabled on your project: `container.googleapis.com`, `compute.googleapis.com`, `artifactregistry.googleapis.com`, `cloudbuild.googleapis.com`, `storage.googleapis.com`, `iam.googleapis.com`, `cloudresourcemanager.googleapis.com`, and `serviceusage.googleapis.com`.
* Identity and Access Management (IAM) roles granted to the user running the sample:
  - Kubernetes Engine Admin (`roles/container.admin`)
  - Compute Admin (`roles/compute.admin`)
  - Service Account Admin (`roles/iam.serviceAccountAdmin`)
  - Service Account User (`roles/iam.serviceAccountUser`)
  - Project IAM Admin (`roles/resourcemanager.projectIamAdmin`)
  - Storage Admin (`roles/storage.admin`)
  - Artifact Registry Administrator (`roles/artifactregistry.admin`)
  - Cloud Build Editor (`roles/cloudbuild.builds.editor`)
  - Service Usage Admin (`roles/serviceusage.serviceUsageAdmin`)
  - Logs Viewer (`roles/logging.viewer`)

## Run the sample

To execute this sample, follow these steps:

1. Authenticate `gcloud` and Application Default Credentials:

   ```bash
   gcloud auth login
   gcloud auth application-default login
   ```

2. Open `0_env.sh`, replace the `YOUR_*` placeholders (`PROJECT_ID`, `REGION`, `ZONE`, `CLUSTER_NAME`, `RESERVATION_NAME`, `TF_STATE_BUCKET`, `BUCKET_NAME`, `AR_REPO`, and `HF_TOKEN`), and source the script. Use a `CLUSTER_NAME` of at most 20 characters.

   ```bash
   source 0_env.sh
   ```

3. Check the local tools and install Cluster Toolkit:

   ```bash
   ./1_setup.sh
   ```

4. Build and push the TorchTitan training image using Cloud Build (about 5-15 minutes):

   ```bash
   ./2_build_image.sh
   ```

5. Deploy the TPU v6e GKE cluster using Cluster Toolkit (about 15-25 minutes):

   ```bash
   ./3_setup_cluster.sh
   ```

6. Upload the tokenizer and run the 30-step pre-training job (about 4-6 minutes after the Pods start):

   ```bash
   ./4_train_model.sh
   ```

7. Review the job status, training metrics, and outputs:

   ```bash
   ./5_monitor_training.sh
   ```

## Verify the results

To verify that the pre-training workload ran successfully:

1. Run the validation script:

   ```bash
   ./*_validation.sh
   ```

2. Confirm that the output reports all checks passing, similar to the following (exact values can vary):
   - `JobSet <CLUSTER_NAME>-qwen3 has the Completed condition.` and `All 4 Pods succeeded.`
   - `First step: 1 (loss 12.33584). Last step: 30 (loss 9.17523).`
   - `Loss decreased from 12.33584 to 9.17523.`
   - `MFU benchmark summary: ... [mfu_benchmark] start_step=10 final_step=30 measured_steps=20 ...`
   - `Found torchtitan_config.json and TensorBoard event files.`
   - `Validation passed!`

   Because training starts from random weights on real C4 data, the loss is still high after 30 steps. This is expected.

## Clean up

To clean up the resources created by this sample, run the cleanup script:

```bash
./cleanup.sh
```

## Additional resources

* [TorchTitan Qwen3-30B-A3B recipe for TPU7x](https://github.com/AI-Hypercomputer/tpu-recipes/tree/main/training/ironwood/torchtitan/qwen3-30b-a3b/tpu7x-4x4x4)
* [About Cloud TPU reservations](https://cloud.google.com/tpu/docs/about-tpu-reservations)
* [GKE consumption options in Cluster Toolkit](https://cloud.google.com/cluster-toolkit/docs/deploy/gke/gke-consumption-options)
* [Automated TPU environment deployment with Cluster Toolkit](https://cloud.google.com/cluster-toolkit/docs/deploy/gke/gke-tpu-overview)
* [TorchTitan for TPU on GitHub](https://github.com/google-pytorch/torchtitan)
