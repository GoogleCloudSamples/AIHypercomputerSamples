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

# [START hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_sbatch]
#SBATCH --job-name=qwen3-30b-a3b-pretrain
#SBATCH --dependency=singleton
#SBATCH --partition=a4high
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=1
#SBATCH --gpus-per-node=8
#SBATCH --exclusive
#SBATCH --mem=0
#SBATCH --time=02:00:00
#SBATCH --output=%x-%j.out
set -euo pipefail
export WORK_DIR="${HOME}/qwen3-30b-a3b"
export CONTAINER_SQSH="${WORK_DIR}/images/nemo-26.08.01.sqsh"
export MASTER_ADDR="$(scontrol show hostnames "${SLURM_JOB_NODELIST}" | head -n 1)"
export MASTER_PORT=29500
export NNODES="${SLURM_JOB_NUM_NODES}"
export GPUS_PER_NODE=8
# A4 topology-aligned 4D + DP sharding across 16 NVIDIA B200 GPUs:
# EP=8 intra-node NVLink (HybridEP + full_iteration CUDA Graphs), TP=1, PP=1, CP=1,
# and cross-node Dense DP=16 / Expert DP=2 over 400 Gbps gIB RoCEv2 RDMA.
export TP="${TP:-1}"
export PP="${PP:-1}"
export CP="${CP:-1}"
export EP="${EP:-8}"
export DENSE_DP=$(( NNODES * GPUS_PER_NODE / (TP * PP * CP) ))
export EXPERT_DP=$(( NNODES * GPUS_PER_NODE / (EP * PP) ))
export MBS="${MBS:-4}"
export GBS="${GBS:-$(( 512 * NNODES ))}"
export SEQ_LEN="${SEQ_LEN:-4096}"
export TRAIN_ITERS="${TRAIN_ITERS:-50}"
export SAVE_INTERVAL="${SAVE_INTERVAL:-25}"
export EMPTY_UNUSED_MEMORY_LEVEL="${EMPTY_UNUSED_MEMORY_LEVEL:-0}"
echo "Nodes: $(scontrol show hostnames "${SLURM_JOB_NODELIST}" | tr '\n' ' ')"
echo "World size: $(( NNODES * GPUS_PER_NODE )) GPUs | TP=${TP} PP=${PP} CP=${CP} EP=${EP} Dense_DP=${DENSE_DP} Expert_DP=${EXPERT_DP} | GBS=${GBS} MBS=${MBS} SEQ_LEN=${SEQ_LEN} TRAIN_ITERS=${TRAIN_ITERS}"
srun --ntasks-per-node=1 --cpus-per-task="${SLURM_CPUS_ON_NODE}" --kill-on-bad-exit=1 \
  --container-image="${CONTAINER_SQSH}" \
  --container-mounts="${HOME}:${HOME},/mnt/localssd:/mnt/localssd" \
  --container-writable \
  bash -c '
    set -eo pipefail
    /sbin/ldconfig 2>/dev/null || true
    # Configure NCCL + GPUDirect RDMA (gIB) via NeMo 26.08.01 pre-installed GCP plugin,
    # keeping /usr/lib/<arch>-linux-gnu ahead so container NCCL 2.30.7 is never shadowed.
    echo "[Node ${SLURM_NODEID}] Sourcing /etc/gcp_nccl_init.sh"
    source /etc/gcp_nccl_init.sh
    export LD_LIBRARY_PATH="/usr/lib/$(uname -m)-linux-gnu:${LD_LIBRARY_PATH:-}"
    export NCCL_SOCKET_IFNAME="enp0s19,enp192s20"
    export GLOO_SOCKET_IFNAME="enp0s19"
    export NCCL_DEBUG="${NCCL_DEBUG:-WARN}"
    export OMP_NUM_THREADS=4
    export PYTHONUNBUFFERED=1
    # Disable expandable_segments while keeping max_split_size_mb:512 and graph_capture_record_stream_reuse so
    # PersistentAsyncCaller CUDA IPC avoids driver VA/handle exhaustion and bounds fragmentation on 128-expert MoE.
    # EMPTY_UNUSED_MEMORY_LEVEL defaults to 0 (avoids per-step empty_cache() slowdown; peak VRAM headroom is tight
    # with mem-alloc-retires=1, so override with EMPTY_UNUSED_MEMORY_LEVEL=1 sbatch ... if scaling up hits resume OOM).
    # dist.distributed_timeout_minutes=30 is a preventive safeguard for slower cross-zone/cross-region Lustre loads.
    export PYTORCH_CUDA_ALLOC_CONF="expandable_segments:False,max_split_size_mb:512,graph_capture_record_stream_reuse:True"
    if [[ -d /opt/Megatron-Bridge/3rdparty/Megatron-LM/megatron/core/datasets ]]; then
      make -C /opt/Megatron-Bridge/3rdparty/Megatron-LM/megatron/core/datasets >/dev/null 2>&1 || true
    fi
    # Authorize NVRx persistent async checkpoint child workers (same UID) to duplicate CUDA IPC
    # file descriptors via pidfd_getfd under Ubuntu 24.04 (kernel.yama.ptrace_scope=1) without
    # modifying bootstrap.py. Security boundary: runs as an unprivileged process (CapEff=0) inside
    # this ephemeral per-job Enroot container namespace (no sudo, no host sysctl changes, no
    # elevated Linux capabilities; only same-UID processes in this job namespace can ptrace).
    PRCTL_SITE="/tmp/nvrx_prctl_${SLURM_JOB_ID}"
    mkdir -p "${PRCTL_SITE}" "${WORK_DIR}/checkpoints" "${WORK_DIR}/data-cache" "${WORK_DIR}/tb-logs"
    cat <<'\''PYEOF'\'' > "${PRCTL_SITE}/sitecustomize.py"
import ctypes
ctypes.CDLL("libc.so.6").prctl(0x59616D61, ctypes.c_ulong(-1), 0, 0, 0)
PYEOF
    export PYTHONPATH="${PRCTL_SITE}:${PYTHONPATH:-}"
    if [[ "${SLURM_NODEID:-0}" -eq 0 ]]; then
      python3 - <<'\''PYEOF'\'' || echo "WARNING: version probe failed"
import importlib.metadata as m, re
norm = lambda s: re.sub(r"[-_.]+", "-", s).lower()
dists = {norm(d.metadata.get("Name") or ""): d.version for d in m.distributions()}
vers = {p: dists.get(p, "n/a") for p in ("megatron-bridge", "megatron-core", "transformer-engine", "torch")}
try:
    import torch
    v = torch.cuda.nccl.version()
    vers["torch-compiled-nccl"] = ".".join(map(str, v)) if isinstance(v, tuple) else str(v)
except Exception:
    vers["torch-compiled-nccl"] = "n/a"
print("Container versions:", vers)
PYEOF
    fi
    cd /opt/Megatron-Bridge
    torchrun \
      --nproc_per_node="${GPUS_PER_NODE}" \
      --nnodes="${NNODES}" \
      --node_rank="${SLURM_NODEID}" \
      --master_addr="${MASTER_ADDR}" \
      --master_port="${MASTER_PORT}" \
      scripts/performance/bootstrap.py \
        --model_family_name qwen \
        --model_recipe_name qwen3_30b_a3b \
        --gpu b200 \
        --num_gpus "$(( NNODES * GPUS_PER_NODE ))" \
        --gpus_per_node "${GPUS_PER_NODE}" \
        --compute_dtype fp8_mx \
        --seq_length "${SEQ_LEN}" \
        --global_batch_size "${GBS}" \
        --micro_batch_size "${MBS}" \
        --tensor_model_parallel_size "${TP}" \
        --pipeline_model_parallel_size "${PP}" \
        --context_parallel_size "${CP}" \
        --expert_model_parallel_size "${EP}" \
        --cuda_graph_impl local \
        --cuda_graph_scope full_iteration \
        --moe_a2a_overlap true \
        --moe_flex_dispatcher_backend hybridep \
        --max_steps "${TRAIN_ITERS}" \
        --data rp2 \
        --dataset_paths "${WORK_DIR}/dataset/c4_qwen3_text_document" \
        --index_mapping_dir "${WORK_DIR}/data-cache" \
        --save_dir "${WORK_DIR}/checkpoints" \
        --load_dir "${WORK_DIR}/checkpoints" \
        --save_interval "${SAVE_INTERVAL}" \
        tokenizer.tokenizer_model="${WORK_DIR}/tokenizer" \
        checkpoint.async_save=True \
        checkpoint.use_persistent_ckpt_worker=True \
        logger.log_throughput=True \
        logger.tensorboard_dir="${WORK_DIR}/tb-logs" \
        train.manual_gc_interval=100 \
        dist.distributed_timeout_minutes=30 \
        train.empty_unused_memory_level="${EMPTY_UNUSED_MEMORY_LEVEL}"
  '
# [END hypercomputer_gpu_train_qwen_megatron_slurm_pretrain_sbatch]
