# Serve Gemma 4 26B on a multi-host TPU v6e GKE cluster with llm-d

This code sample is intended for AI/ML engineers and demonstrates how to benchmark serving the Gemma 4 26B (`google/gemma-4-26B-A4B-it`) mixture of experts model on Google Kubernetes Engine (GKE) by using two multi-host Cloud TPU v6e (Trillium) slices, vLLM TorchTPU, and the llm-d router in Standalone mode.

Note: This sample doesn't demonstrate how to fine-tune the model, serve multimodal image inputs, configure Virtual Private Cloud (VPC) networks from scratch, or run llm-d in Gateway mode with an InferencePool for production live inference. It also doesn't use prefill-decode disaggregation.

The scripts in this directory deploy the infrastructure and run the AI/ML workload on AI Hypercomputer. The sample creates a GKE Standard cluster with two `ct6e-standard-4t` TPU node pools, each in a `2x4` topology (eight TPU v6e chips across two nodes per node pool, for a total of 16 TPU v6e chips). A LeaderWorkerSet deploys two independent two-host replicas, one per slice. In each replica, the leader Pod starts a Ray head node, waits for the worker Pod to join, and launches `vllm serve` with tensor parallelism across all eight chips. The llm-d router runs in Standalone mode, selects the Ready leader Pods by label instead of using an InferencePool, and balances requests across both replicas. A Kubernetes Job then runs an 8,192-token input and 1,024-token output (8k/1k) `vllm bench serve` workload through the router. The sample includes the following files:

* `0_env.sh`: Contains the starting environment variables, such as the project ID, region, zone, reservation name, Hugging Face token, vLLM TorchTPU image, namespace, and run name.
* `1_setup.sh`: Creates the GKE cluster and two TPU v6e `2x4` node pools using a reservation, configures `kubectl` credentials, and installs the LeaderWorkerSet controller.
* `2_deploy_router.sh`: Clones the llm-d repository, creates the namespace and the run-scoped Hugging Face Secret, and installs the llm-d router in Standalone mode by using Helm.
* `3_deploy_model.sh`: Deploys the vLLM TorchTPU server LeaderWorkerSet and waits until both replicas finish downloading the model, compiling, and pass their readiness probes.
* `4_interact_with_model.sh`: Sends a chat completion request to the model through the llm-d router.
* `5_run_benchmark.sh`: Runs the 8k/1k `vllm bench serve` benchmark Job through the llm-d router and waits for it to complete.
* `*_validation.sh`: Verifies that the router and both model replicas are Ready, that a chat completion succeeds through the router, and that the benchmark reports successful requests.
* `cleanup.sh`: Terminates all created resources.
* `docs_snippets.sh`: Contains command snippets used only in the tutorial documentation for steps that differ from the automated scripts.
* `gemma4-server.yaml`: Defines the Hyperdisk Balanced StorageClass and the multi-host vLLM TorchTPU LeaderWorkerSet.
* `gemma4-benchmark-8k1k.yaml`: Defines the 8k/1k benchmark Job.
* `router-values.yaml`: Configures the llm-d router Endpoint Picker plugins and label-based model server selection.
* `metadata.yaml`: Defines sample metadata, such as the expected runtime for automated testing.

For the complete step-by-step tutorial of how to use this sample, see the official Google Cloud documentation: Serve Gemma 4 26B on GKE with multi-host llm-d routing with vLLM TorchTPU on TPU v6e accelerators (TODO: add the link when the tutorial is published).

## Before you begin

Before you run this sample, ensure you have the following:

* A Google Cloud project with billing enabled. Running this sample provisions billable Google Cloud resources including:
  - GKE Standard cluster
  - Compute Engine `e2-standard-4` CPU VMs for the default node pool
  - Cloud TPU v6e: four `ct6e-standard-4t` nodes in two `2x4` node pools (16 TPU v6e chips)
  - Four 200 GiB Hyperdisk Balanced volumes for the model and compilation caches
  
  You are billed for these resources for the time that they are running. To avoid incurring charges, delete the resources when you have finished running the sample.
* Quota and an active reservation (`RESERVATION_NAME`) for 16 TPU v6e chips (four `ct6e-standard-4t` nodes, two `2x4` slices) in your chosen zone.
* At least 800 GB of available Hyperdisk Balanced or Persistent Disk SSD quota and sufficient in-use regional external IPv4 address quota in your chosen region.
* The Kubernetes Engine API (`container.googleapis.com`) enabled in your project.
* A valid Hugging Face token (`HF_TOKEN`) with access to the `google/gemma-4-26B-A4B-it` model.
* The `gcloud`, `kubectl`, `gke-gcloud-auth-plugin`, `helm`, `git`, `envsubst`, and `jq` CLI tools installed.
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

2. Create the GKE cluster and TPU v6e node pools, and install LeaderWorkerSet:

   ```bash
   ./1_setup.sh
   ```

3. Install the llm-d router:

   ```bash
   ./2_deploy_router.sh
   ```

4. Deploy the vLLM TorchTPU server. Initial startup takes approximately 15 to 25 minutes while the Pods download the model weights and compile the model:

   ```bash
   ./3_deploy_model.sh
   ```

5. Send an inference request through the llm-d router:

   ```bash
   ./4_interact_with_model.sh
   ```

6. Run the 8k/1k benchmark. The benchmark takes approximately 10 minutes to complete:

   ```bash
   ./5_run_benchmark.sh
   ```

## Verify the results

To verify that the workload ran successfully:

1. Run the validation script, which checks the router and leader Pods, sends a chat completion request through `http://${RUN_NAME}-epp:8000`, and checks the benchmark Job logs:

   ```bash
   ./*_validation.sh
   ```

2. You should see `Chat completion validation succeeded!`, the `Serving Benchmark Result` block with metrics such as output token throughput, total token throughput, time to first token (TTFT), and time per output token (TPOT), `Benchmark validation succeeded: 512 successful requests.`, and finally `Validation passed`.

   You can also inspect the benchmark logs directly:

   ```bash
   kubectl logs -n "${NAMESPACE}" job/"${RUN_NAME}-bench"
   ```

## Clean up

To clean up the resources created by this sample, run the cleanup script:

```bash
./cleanup.sh
```
  
## Additional resources
  
* Serve Gemma 4 26B on GKE with multi-host llm-d routing with vLLM TorchTPU on TPU v6e accelerators (TODO: add the link when the tutorial is published)
* [vLLM TorchTPU](https://github.com/vllm-project/vllm-torchtpu)
* [llm-d](https://llm-d.ai/)
* [TPU v6e (Trillium)](https://docs.cloud.google.com/tpu/docs/v6e)
* [About GKE Inference Gateway powered by llm-d](https://docs.cloud.google.com/kubernetes-engine/docs/concepts/about-gke-inference-gateway)
