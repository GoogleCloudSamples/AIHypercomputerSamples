# Fine-tune Qwen3 30B on a TPU GKE cluster

This code sample is intended for AI/ML engineers and demonstrates how to run multi-host reinforcement learning (GRPO) post-training for the Qwen3 30B A3B model on a Google Kubernetes Engine (GKE) cluster with Cloud TPUs.

Note: This sample doesn't demonstrate how to prepare a dataset or serve the model in production.

The scripts in this directory deploy the infrastructure and run the AI/ML workload on AI Hypercomputer. The sample uses Cluster Toolkit to provision a GKE cluster with a `v6e-32` (`ct6e-standard-4t`, `4x8` topology) TPU node pool, an `e2-standard-8` system node pool, and an `n4-standard-64` Pathways coordinator CPU node pool (`cpu-np`). It uses the prebuilt MaxText container image (`us-docker.pkg.dev/cloud-tpu-images/maxtext-images/tpu_post_training:0.2.4`), converts the model from Hugging Face to MaxText format, runs the GRPO RL workload with Pathways, and converts the trained checkpoint back to Hugging Face format. The sample includes the following files:

* `0_env.sh`: Sets, validates, and persists non-secret environment variables (`~/.config/aihypercomputer/pt-cuj-003-qwen.env`, excluding `HF_TOKEN`).
* `1_prerequisites.sh`: Downloads the OS/architecture-appropriate Cluster Toolkit `gcluster` bundle (`v1.103.0`) and runs project, reservation, and Hugging Face token preflight checks.
* `2_build_image.sh`: Creates the Cloud Storage bucket used for checkpoints and Pathways artifacts (uses the prebuilt `tpu_post_training:0.2.4` image; no Docker build required).
* `3_setup_cluster.sh`: Copies and updates the `gke-tpu-v6e-advanced.yaml` blueprint, deploys the GKE cluster with `--download-dependencies`, configures `kubectl` and `gcluster job` defaults, stores `HF_TOKEN` in the `hf-secret` Kubernetes Secret, and patches `./gke-templates` for `secretKeyRef` and coordinator memory limits.
* `4_convert_model.sh`: Checks for active workloads on the TPU slice and converts `Qwen/Qwen3-30B-A3B-Instruct-2507` from Hugging Face format to MaxText format.
* `5_train_model.sh`: Submits the GRPO RL training workload with unique job/run names, checkpoint collision guards, and evaluation enabled (`num_test_batches=1`).
* `6_convert_model_hf.sh`: Verifies the actor checkpoint exists and converts the trained model back to Hugging Face format.
* `cleanup.sh`: Deletes `hf-secret`, destroys the cluster (with zonal/regional, network, firewall, and service account fallbacks), deletes the tutorial and blueprint-created Cloud Storage buckets, and removes local files after confirming cluster teardown.
* `docs_snippets.sh`: Contains command snippets referenced by the tutorial documentation for interactive authentication, cross-terminal log streaming, verification, and cleanup.

For the complete step-by-step tutorial of how to use this sample, see the official Google Cloud documentation: [Run multi-host RL training for Qwen3-30b-a3b on TPU v6e](https://docs.cloud.google.com/ai-hypercomputer/docs/tutorials/tpu/run-qwen3-30b-a3b-rl-maxtext).

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - GKE cluster (`e2-standard-8` system node pool)
  - Cloud TPU (`v6e-32` node pool, 8 `ct6e-standard-4t` VMs with 32 v6e chips)
  - Compute Engine (`n4-standard-64` Pathways coordinator CPU node pool `cpu-np`)
  - Cloud Storage buckets

  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* Quota and an active reservation (`RESERVATION`) for Cloud TPU `v6e-32` (32 TPU v6e chips, `4x8` topology) in your chosen zone.
* A valid Hugging Face token (`HF_TOKEN`) with access to the `Qwen/Qwen3-30B-A3B-Instruct-2507` model.
* The `gcloud`, `kubectl`, `gke-gcloud-auth-plugin`, `curl`, `tar`, and `python3` CLI tools installed (`1_prerequisites.sh` downloads the Cluster Toolkit `gcluster` binary automatically, and `gcluster deploy --download-dependencies` downloads Terraform automatically).
* Identity and Access Management (IAM) permissions to enable Google Cloud APIs, create GKE clusters, create Cloud Storage buckets, and manage service accounts (`roles/tpu.admin`, `roles/container.admin`, `roles/compute.admin`, `roles/storage.admin`, `roles/iam.serviceAccountUser`, `roles/iam.serviceAccountAdmin`, `roles/resourcemanager.projectIamAdmin`, and `roles/serviceusage.serviceUsageAdmin`).

## Run the sample

To execute this sample, follow these steps:

1. Open `0_env.sh`, replace all `YOUR_*` placeholders, and source it:

   ```bash
   source 0_env.sh
   ```

2. Download `gcluster` and run preflight checks:

   ```bash
   ./1_prerequisites.sh
   ```

3. Create the Cloud Storage bucket:

   ```bash
   ./2_build_image.sh
   ```

4. Deploy and configure the GKE cluster, `hf-secret`, and `./gke-templates`:

   ```bash
   ./3_setup_cluster.sh
   ```

5. Convert the Hugging Face model to MaxText format:

   ```bash
   ./4_convert_model.sh
   ```

6. Run GRPO RL training:

   ```bash
   ./5_train_model.sh
   ```

7. Convert the trained model back to Hugging Face format:

   ```bash
   ./6_convert_model_hf.sh
   ```

## Verify the results

To verify that the workload ran successfully:

1. Load the saved environment and run state (if checking from a new terminal), then inspect the training job status and logs:

   ```bash
   source ~/.config/aihypercomputer/pt-cuj-003-qwen.env
   source ~/.config/aihypercomputer/qwen3-30b-rl.run_state
   ./gcluster job list
   kubectl logs -f \
     -l "jobset.sigs.k8s.io/jobset-name=${RL_JOB_NAME},jobset.sigs.k8s.io/replicatedjob-name=pathways-head" \
     -c workload-container
   ```

2. Verify that the logs output `Post RL Training: ... mean_reward=...` and `./gcluster job list` shows the status of `${RL_JOB_NAME}` as `Succeeded`.

3. Verify that the training checkpoints and converted Hugging Face model files are generated in your Cloud Storage bucket:

   ```bash
   gcloud storage ls -r "gs://${GCS_BUCKET}/${MODEL_NAME}/trained/${RUN_NAME}/checkpoints/actor/"
   gcloud storage ls -r -l --readable-sizes "gs://${GCS_BUCKET}/${MODEL_NAME}/hf-trained/${RUN_NAME}/"
   ```

## Clean up

To clean up all resources created by this sample (cluster, `hf-secret`, Cloud Storage buckets, dangling service accounts, and local files), run the cleanup script:

```bash
./cleanup.sh
```

## Additional resources

* [Run multi-host RL training for Qwen3-30b-a3b on TPU v6e](https://docs.cloud.google.com/ai-hypercomputer/docs/tutorials/tpu/run-qwen3-30b-a3b-rl-maxtext)
