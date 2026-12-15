# Serve Qwen3 Coder 30B on a multi-host TPU v6e GKE cluster with llm-d

This code sample is intended for AI/ML engineers and demonstrates how to benchmark serving the `Qwen/Qwen3-Coder-30B-A3B-Instruct-FP8` model on Google Kubernetes Engine (GKE) by using two multi-host Cloud TPU v6e slices, vLLM TorchTPU, and the llm-d router in Standalone mode with prefill/decode (PD) disaggregation.

Note: This sample doesn't demonstrate how to fine-tune the model or run llm-d in Gateway mode for production live inference.

The scripts in this directory create a GKE cluster with two TPU v6e `2x4` node pools, deploy one prefill slice and one decode slice by using LeaderWorkerSet and Ray, route requests through the llm-d router, and run an 8k/1k `vllm bench serve` benchmark. The sample includes the following files:

* `0_env.sh`: Contains the starting environment variables, such as the project ID, region, zone, reservation name, Hugging Face token, and container images.
* `1_setup.sh`: Creates the GKE cluster and two TPU v6e node pools, and installs LeaderWorkerSet.
* `2_deploy_router.sh`: Creates the namespace and Hugging Face Secret, and installs the llm-d router by using Helm.
* `3_deploy_model.sh`: Deploys the prefill and decode vLLM servers and waits until they are Ready.
* `4_interact_with_model.sh`: Sends a chat completion request through the llm-d router.
* `5_run_benchmark.sh`: Runs the 8k/1k benchmark Job through the llm-d router.
* `*_validation.sh`: Checks the router, the prefill and decode servers, a code completion request, and the benchmark results.
* `cleanup.sh`: Terminates all created resources.
* `docs_snippets.sh`: Contains command snippets used only in the tutorial documentation for steps that differ from the automated scripts.
* `qwen3-coder-30b-pd-server.yaml`: Defines the prefill and decode LeaderWorkerSets and the Hyperdisk Balanced StorageClass.
* `qwen3-coder-30b-benchmark-8k1k.yaml`: Defines the benchmark Job.
* `router-values.yaml`: Configures the llm-d router for PD disaggregation.
* `metadata.yaml`: Defines sample metadata, such as the expected runtime for automated testing.

For the complete step-by-step tutorial of how to use this sample, see the official Google Cloud documentation: Serve Qwen3 Coder 30B on GKE with multi-host llm-d routing with vLLM TorchTPU on TPU v6e accelerators (TODO: add the link when the tutorial is published).

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - GKE Standard cluster
  - Compute Engine `e2-standard-4` VMs
  - Cloud TPU v6e: four `ct6e-standard-4t` nodes (16 TPU v6e chips)
  - Four 150 GiB Hyperdisk Balanced volumes

  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* A reservation (`RESERVATION_NAME`) for 16 TPU v6e chips in your chosen zone.
* At least 600 GB of Hyperdisk Balanced quota in your chosen region.
* A valid Hugging Face token (`HF_TOKEN`) with access to the `Qwen/Qwen3-Coder-30B-A3B-Instruct-FP8` model.
* The `gcloud`, `kubectl`, `helm`, `git`, `envsubst`, and `jq` CLI tools installed.
* The Kubernetes Engine Admin (`roles/container.admin`) Identity and Access Management (IAM) role.
* The Compute Admin (`roles/compute.admin`) IAM role.
* The Service Account User (`roles/iam.serviceAccountUser`) IAM role.
* The Service Usage Consumer (`roles/serviceusage.serviceUsageConsumer`) IAM role.

## Run the sample

To execute this sample, follow these steps:

1. Open `0_env.sh` and update the `PROJECT_ID`, `REGION`, `ZONE`, `CLUSTER_NAME`, `RESERVATION_NAME`, and `HF_TOKEN` variables, and then source the file:

   ```bash
   source 0_env.sh
   ```

2. Create the GKE cluster and TPU node pools:

   ```bash
   ./1_setup.sh
   ```

3. Install the llm-d router:

   ```bash
   ./2_deploy_router.sh
   ```

4. Deploy the prefill and decode vLLM servers (approximately 15 to 25 minutes):

   ```bash
   ./3_deploy_model.sh
   ```

5. Send an inference request:

   ```bash
   ./4_interact_with_model.sh
   ```

6. Run the benchmark (approximately 10 minutes):

   ```bash
   ./5_run_benchmark.sh
   ```

## Verify the results

To verify that the workload ran successfully:

1. Run the validation script:

   ```bash
   ./*_validation.sh
   ```

2. You should see `Code completion validation succeeded!`, `Benchmark validation succeeded: 512 successful requests.`, and `Validation passed`.

## Clean up

To clean up the resources created by this sample, run the cleanup script:

```bash
./cleanup.sh
```

## Additional resources

* Serve Qwen3 Coder 30B on GKE with multi-host llm-d routing with vLLM TorchTPU on TPU v6e accelerators (TODO: add the link when the tutorial is published)
* [vLLM TorchTPU](https://github.com/vllm-project/vllm-torchtpu)
* [llm-d](https://llm-d.ai/)
* [TPU v6e (Trillium)](https://docs.cloud.google.com/tpu/docs/v6e)
