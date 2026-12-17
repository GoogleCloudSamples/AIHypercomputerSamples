# Pre-train Qwen3-30B-A3B on an A4 Slurm cluster

This code sample is intended for AI/ML engineers, researchers, and platform administrators and demonstrates how to pre-train the Qwen3-30B-A3B Mixture-of-Experts (MoE) model with randomly initialized weights on a multi-host A4 Slurm cluster on Compute Engine using Cluster Toolkit, Google Cloud Managed Lustre, NVIDIA NeMo, and Megatron-Bridge.

Note: This sample doesn't demonstrate fine-tuning, serving the model in a production environment, or configuring Virtual Private Cloud (VPC) networks manually outside Cluster Toolkit.

The scripts in this directory deploy the infrastructure and run the pre-training workload on AI Hypercomputer. The sample uses Cluster Toolkit (`gcluster` `v1.110.0`) to provision a 2-node `a4-highgpu-8g` Slurm cluster (16 NVIDIA B200 GPUs total) connected over 400 Gbps `gIB` RoCEv2 GPUDirect Remote Direct Memory Access (RDMA), with NVIDIA Enroot and Pyxis container support and a 36,000 GiB Managed Lustre parallel file system mounted at `/home`. It stripes the dataset and checkpoint directories across all Managed Lustre object storage targets (OSTs), imports `nvcr.io/nvidia/nemo:26.08.01` into an Enroot squashfs image, downloads the public `Qwen/Qwen3-30B-A3B` tokenizer and `config.json`, tokenizes 100,000 English documents from `allenai/c4` into Megatron `IndexedDataset` files, runs Megatron-Bridge's official B200 MXFP8 recipe (`scripts/performance/bootstrap.py` with Tensor Parallelism `TP=1`, Pipeline Parallelism `PP=1`, Context Parallelism `CP=1`, intra-node NVLink Expert Parallelism `EP=8` using `HybridEP` and `full_iteration` CUDA graphs, and cross-node Data Parallelism `Dense DP=16` and `Expert DP=2` over `gIB` RDMA) for 50 iterations with mid-run asynchronous `torch_dist` checkpointing (`--save_interval 25`), verifies checkpoint resumption through iteration 55, and archives `iter_0000055` from a compute node to a dedicated unversioned Cloud Storage bucket. The sample includes the following files:

* `0_env.sh`: Configures the starting environment variables, including the project ID, region, zone, Managed Lustre zone, cluster name, Terraform state bucket, checkpoint archive bucket, A4 reservation name, Cluster Toolkit version, node count, and Managed Lustre size.
* `1_setup_cluster.sh`: Downloads Cluster Toolkit, creates the versioned Terraform state bucket and unversioned archive bucket, checks Managed Lustre visibility, configures `a4high-slurm-deployment.yaml` and `install_ansible: true`, deploys the 2-node A4 Slurm cluster, and verifies login node SSH access, the Managed Lustre mount, GPUs, and RDMA network interface controllers (NICs).
* `2_prepare_data.sh`: Uploads the workload scripts to the Slurm login node, submits `prepare_dataset.sbatch`, waits for completion, and saves the dataset preparation log to `data_prep.log`.
* `3_pretrain.sh`: Submits the 2-node, 50-iteration pre-training job, waits for completion while printing progress and benchmark summary output, inspects the Managed Lustre checkpoints, and saves the Run 1 log to `pretrain_run1.log`.
* `4_resume_training.sh`: Verifies that iteration 50 is the latest checkpoint, submits the resumed pre-training job with `TRAIN_ITERS=55`, waits for completion with summary verification, and saves the resume log to `pretrain_resume.log`.
* `5_archive_checkpoint.sh`: Uploads `iter_0000055` from an `a4-highgpu-8g` compute node to the dedicated unversioned Cloud Storage archive bucket, verifies matching `.distcp` shard counts, publishes the latest checkpoint pointer files, and lists archived objects.
* `*_validation.sh`: Verifies the Managed Lustre artifacts and OST striping, Run 1 startup logs, asynchronous checkpoint confirmations, loss convergence with zero skipped or `NaN` iterations, checkpoint resumption from iteration 50 through iteration 55, and Cloud Storage archive shard parity.
* `cleanup.sh`: Checks for VPC network substring collisions before running `gcluster destroy --robust --auto-approve`, verifies zero remaining VPC networks, Compute Engine virtual machines (VMs), or Managed Lustre instances before deleting the Terraform state and archive Cloud Storage buckets, and removes local working artifacts.
* `docs_snippets.sh`: Contains command snippets used only in the tutorial documentation for steps that differ from the automated scripts, including authentication, optional service account and reservation checks, the optional NCCL RDMA bandwidth diagnostic, script downloads, and live `tail -F` log streaming.
* `metadata.yaml`: Defines sample metadata, such as the expected runtime for automated testing.
* `prepare_dataset.sbatch`: Configures the Slurm batch job that stripes `dataset/` and `checkpoints/`, imports `nvcr.io/nvidia/nemo:26.08.01` to `nemo-26.08.01.sqsh`, downloads the public `Qwen/Qwen3-30B-A3B` tokenizer and `config.json`, and tokenizes 100,000 `allenai/c4` English documents.
* `pretrain_qwen3_30b_a3b.sbatch`: Configures the 2-node Slurm and Pyxis batch job that runs `nvcr.io/nvidia/nemo:26.08.01` and Megatron-Bridge `scripts/performance/bootstrap.py` with container-bundled `/etc/gcp_nccl_init.sh` and asynchronous `torch_dist` checkpointing.
* `summarize_benchmark.py`: Parses steady-state step latency, per-GPU `TFLOP/s`, cluster token throughput, `lm loss`, MoE load-balancing loss, and checkpoint save or load events from a Slurm job log.

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - Compute Engine VMs, including 2 `a4-highgpu-8g` GPU nodes (16 NVIDIA B200 GPUs total), the Slurm controller VM, and the Slurm login VM
  - A 36,000 GiB Managed Lustre instance (`500 MBps/TiB` tier) mounted at `/home`
  - Cloud Storage buckets for Terraform state (`BUCKET_NAME`), archived checkpoints (`ARCHIVE_BUCKET`), and the blueprint-managed `/gcs` bucket

  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* Quota and an active 2-node specific `a4-highgpu-8g` (16 NVIDIA B200 GPUs) reservation (`RESERVATION_NAME`) in your target zone (`ZONE`), plus at least `36,000 GiB` of Managed Lustre `Capacity` quota and `18 GBps` of `Throughput` quota in `LUSTRE_ZONE`. Set `LUSTRE_ZONE` in `0_env.sh` to the same zone as `ZONE` for the lowest latency and to avoid cross-region network egress charges, or to a supported zone in another region with quota when your compute zone or region lacks Managed Lustre capacity (if left as the placeholder, it defaults to `ZONE`).
* Outbound HTTPS internet access from your workstation and the Slurm nodes to pull `nvcr.io/nvidia/nemo:26.08.01` from NVIDIA NGC, `nccl-plugin-gib-diagnostic:v1.1.4` from Artifact Registry (for the optional diagnostic in `docs_snippets.sh`), the public `Qwen/Qwen3-30B-A3B` tokenizer and `allenai/c4` shard from Hugging Face, and Cluster Toolkit release bundles from GitHub. No Hugging Face token (`HF_TOKEN`) is required because the model is trained from randomly initialized weights.
* The following CLI tools installed on your workstation: `gcloud`, `curl`, `tar`, and `python3` (`1_setup_cluster.sh` downloads Cluster Toolkit `gcluster` and Terraform automatically using `--download-dependencies`).
* The following Google Cloud APIs enabled on your project: `compute.googleapis.com`, `lustre.googleapis.com`, `servicenetworking.googleapis.com`, `iap.googleapis.com`, `storage.googleapis.com`, `iam.googleapis.com`, `cloudresourcemanager.googleapis.com`, `serviceusage.googleapis.com`, `logging.googleapis.com`, and `monitoring.googleapis.com`.
* Identity and Access Management (IAM) roles granted to the user running Cluster Toolkit, `gcloud compute ssh`, and Metrics Explorer:
  - Compute Admin (`roles/compute.admin`)
  - Compute OS Login (`roles/compute.osLogin`)
  - IAP-secured Tunnel User (`roles/iap.tunnelResourceAccessor`)
  - Google Cloud Managed Lustre Admin (`roles/lustre.admin`)
  - Service Networking Admin (`roles/servicenetworking.networksAdmin`)
  - Storage Admin (`roles/storage.admin`)
  - Service Account User (`roles/iam.serviceAccountUser`)
  - Service Usage Admin (`roles/serviceusage.serviceUsageAdmin`), or Service Usage Consumer (`roles/serviceusage.serviceUsageConsumer`) if all required APIs are already enabled
  - Monitoring Viewer (`roles/monitoring.viewer`)
* If your organization disables the basic Editor role on the Compute Engine default service account (`PROJECT_NUMBER-compute@developer.gserviceaccount.com`), verify that it holds Compute Instance Admin (v1) (`roles/compute.instanceAdmin.v1`), Service Account User (`roles/iam.serviceAccountUser`), Logs Writer (`roles/logging.logWriter`), Monitoring Metric Writer (`roles/monitoring.metricWriter`), and Storage Object Viewer (`roles/storage.objectViewer`). `1_setup_cluster.sh` grants bucket-level Storage Object Admin (`roles/storage.objectAdmin`) on `gs://${ARCHIVE_BUCKET}` automatically.
* If your reservation is shared from another host project (`projects/HOST_PROJECT_ID/reservations/...`), Compute Instance Admin (v1) (`roles/compute.instanceAdmin.v1`) on the reservation host project.

## Run the sample

To execute this sample, follow these steps:

1. Authenticate `gcloud` and Application Default Credentials (ADC):

   ```bash
   gcloud auth login
   gcloud auth application-default login
   ```

2. Open `0_env.sh`, replace the `YOUR_*` placeholders (`PROJECT_ID`, `REGION`, `ZONE`, `LUSTRE_ZONE`, `CLUSTER_NAME`, `BUCKET_NAME`, `ARCHIVE_BUCKET`, and `RESERVATION_NAME`), keeping `CLUSTER_NAME` to 10 characters or fewer (starting with a lowercase letter, lowercase letters and digits only), and source the script:

   ```bash
   source 0_env.sh
   ```

3. Deploy the 2-node A4 Slurm cluster with Managed Lustre using Cluster Toolkit (approximately 20 to 26 minutes including compute node initialization):

   ```bash
   ./1_setup_cluster.sh
   ```

4. Upload the workload scripts, import `nvcr.io/nvidia/nemo:26.08.01`, stripe `dataset/` and `checkpoints/`, and prepare the tokenized C4 dataset on Managed Lustre (approximately 5 to 7 minutes):

   ```bash
   ./2_prepare_data.sh
   ```

5. Run 50 pre-training iterations with mid-run asynchronous checkpointing at iteration 25 (approximately 14 to 16 minutes with same-zone Managed Lustre):

   ```bash
   ./3_pretrain.sh
   ```

6. Verify checkpoint resumption from `iter_0000050` through iteration 55 (approximately 11 to 12 minutes with same-zone Managed Lustre):

   ```bash
   ./4_resume_training.sh
   ```

7. Archive `iter_0000055` and the latest checkpoint pointer files to your unversioned Cloud Storage bucket (approximately 2 minutes with same-zone Managed Lustre):

   ```bash
   ./5_archive_checkpoint.sh
   ```

## Verify the results

To verify that dataset preparation, pre-training, checkpoint resumption, and Cloud Storage archival succeeded:

1. Run the validation script:

   ```bash
   ./*_validation.sh
   ```

2. Confirm the output reports all four verification stages passing:
   - `Verified dataset striping: stripe_count=... (... OSTs).`
   - `Verified iter_0000025: ... .distcp shards and metadata files present.`, `Verified iter_0000050: ... .distcp shards and metadata files present.`, and `Verified iter_0000055: ... .distcp shards and metadata files present.`
   - `Verified Managed Lustre latest_checkpointed_iteration.txt = 55.`
   - `Verified Run 1 loss convergence: iter 1 = ... -> iter 50 = ... (0 skipped, 0 NaN/Inf across ... logged steps).`
   - `Verified resumed iterations 51-55: iter 51 = ... -> iter 55 = ... (0 skipped, 0 NaN/Inf).`
   - `Verified Cloud Storage archive: shards=.../..., latest_checkpointed_iteration.txt=55, latest_train_state.pt present.`
   - `Validation passed: C4 dataset, Managed Lustre striping, mid-run async checkpointing (iter 25 & 50), loss convergence, checkpoint resumption (iter 50 -> 55), and Cloud Storage archive all verified.`

## Clean up

To clean up the resources created by this sample (approximately 16 to 20 minutes; if you want to keep the archived checkpoint in `gs://${ARCHIVE_BUCKET}`, delete the cluster and Terraform state bucket manually instead), run the cleanup script:

```bash
./cleanup.sh
```

## Additional resources

* [AI Hypercomputer documentation](https://docs.cloud.google.com/ai-hypercomputer/docs)
* [A4 VMs with NVIDIA B200 GPUs](https://docs.cloud.google.com/compute/docs/accelerator-optimized-machines#a4-vms)
* [Cluster Toolkit overview](https://docs.cloud.google.com/cluster-toolkit/docs/overview)
* [Google Cloud Managed Lustre overview](https://docs.cloud.google.com/managed-lustre/docs/overview)
* [Test NCCL on Slurm clusters](https://docs.cloud.google.com/ai-hypercomputer/docs/nccl/test-slurm)
* [NVIDIA Megatron-Bridge on GitHub](https://github.com/NVIDIA-NeMo/Megatron-Bridge)
