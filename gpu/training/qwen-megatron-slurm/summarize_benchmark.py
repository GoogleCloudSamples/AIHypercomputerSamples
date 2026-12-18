#!/usr/bin/env python3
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

# [START hypercomputer_gpu_train_qwen_megatron_slurm_summarize_benchmark]
"""Summarize Megatron-Bridge throughput, loss, and checkpoint metrics from a Slurm job log."""
import pathlib
import re
import statistics
import sys
if len(sys.argv) < 2:
    sys.exit("usage: summarize_benchmark.py JOB_LOG [JOB_LOG ...]")
log_path = max((pathlib.Path(p) for p in sys.argv[1:]), key=lambda p: p.stat().st_mtime)
logs = log_path.read_text(errors="replace")
step_pattern = re.compile(
    r"iteration\s+(\d+)/\s*(\d+)\s*\|"
    r".*?elapsed time per iteration \(ms\):\s*([\d.]+)\s*\|"
    r".*?throughput per GPU \(TFLOP/s/GPU\):\s*([\d.]+)\s*\|"
    r".*?global batch size:\s*(\d+)\s*\|"
    r".*?lm loss:\s*([\d.Ee+-]+)\s*\|"
    r"(?:.*?load_balancing_loss:\s*([\d.Ee+-]+)\s*\|)?"
    r".*?number of skipped iterations:\s*(\d+)\s*\|"
    r".*?number of nan iterations:\s*(\d+)\s*\|"
)
world_match = re.search(r"World size:\s*(\d+)", logs) or re.search(r"world_size\s*[:=.]+\s*(\d+)", logs)
seq_match = re.search(r"SEQ_LEN=(\d+)", logs) or re.search(r"seq_length\s*[:=.]+\s*(\d+)", logs)
if not world_match:
    sys.exit(f"ERROR: Could not parse world_size from {log_path}.")
if not seq_match:
    sys.exit(f"ERROR: Could not parse seq_len from {log_path}.")
world_size = int(world_match.group(1))
seq_len = int(seq_match.group(1))
if world_size <= 0 or seq_len <= 0:
    sys.exit(f"ERROR: Invalid parsed geometry (world_size={world_size}, seq_len={seq_len}) in {log_path}.")
steps = [
    {
        "iter": int(m.group(1)),
        "total": int(m.group(2)),
        "ms": float(m.group(3)),
        "tflops": float(m.group(4)),
        "gbs": int(m.group(5)),
        "loss": float(m.group(6)),
        "lb_loss": float(m.group(7)) if m.group(7) else None,
        "skipped": int(m.group(8)),
        "nan": int(m.group(9)),
    }
    for m in step_pattern.finditer(logs)
]
if not steps:
    sys.exit(f"ERROR: No Megatron-Bridge iteration metrics found in {log_path}.")
loaded_ckpts = re.findall(r"successfully loaded checkpoint.*?iteration\s+(\d+)", logs)
async_sched = re.findall(r"scheduled an async checkpoint save at iteration\s+(\d+)", logs)
async_saved = re.findall(r"successfully saved checkpoint from iteration\s+(\d+)", logs)
# Exclude the first 4 warmup / full_iteration CUDA Graph capture steps of the run
# and dynamically exclude checkpoint D2H scheduling steps parsed from the log
# (falling back to multiples of 25 only when no async save events were logged).
post_warmup = steps[4:] if len(steps) > 4 else steps[-1:]
if async_sched:
    ckpt_iters = {int(x) for x in async_sched}
    steady = [s for s in post_warmup if s["iter"] not in ckpt_iters] or post_warmup
else:
    steady = [s for s in post_warmup if s["iter"] % 25 != 0] or post_warmup
tokens_per_step = steady[0]["gbs"] * seq_len
mean_ms = statistics.mean(s["ms"] for s in steady)
p50_ms = statistics.median(s["ms"] for s in steady)
min_ms = min(s["ms"] for s in steady)
mean_tflops = statistics.mean(s["tflops"] for s in steady)
peak_tflops = max(s["tflops"] for s in steady)
cluster_tps = tokens_per_step / (mean_ms / 1000.0)
peak_cluster_tps = tokens_per_step / (min_ms / 1000.0)
gpu_tps = cluster_tps / world_size
total_skipped = sum(s["skipped"] for s in steps)
total_nan = sum(s["nan"] for s in steps)
print(f"=== Qwen3-30B-A3B MoE A4 ({world_size}x B200) Megatron-Bridge Summary ({log_path.name}) ===")
print(f"Iterations parsed             : {steps[0]['iter']}..{steps[-1]['iter']} ({len(steps)} steps; steady-state replay: {len(steady)} steps)")
print(f"Tokens per iteration          : {tokens_per_step:,} (GBS={steady[0]['gbs']}, seq_len={seq_len})")
print(f"Mean step time (steady-state) : {mean_ms:.1f} ms (median: {p50_ms:.1f} ms, min: {min_ms:.1f} ms)")
print(f"Per-GPU compute throughput    : {mean_tflops:.1f} TFLOP/s/GPU (peak: {peak_tflops:.1f} TFLOP/s/GPU)")
print(f"Cluster token throughput      : {cluster_tps:,.1f} tokens/sec ({gpu_tps:,.1f} tok/s/GPU; peak: {peak_cluster_tps:,.1f} tokens/sec)")
print(f"Training lm loss              : {steps[0]['loss']:.4f} (iter {steps[0]['iter']}) -> {steps[-1]['loss']:.4f} (iter {steps[-1]['iter']})")
if steps[-1]["lb_loss"] is not None:
    print(f"MoE load_balancing_loss       : {steps[-1]['lb_loss']:.5f} (iter {steps[-1]['iter']})")
if loaded_ckpts:
    print(f"Resumed from checkpoint       : iter {loaded_ckpts[-1]}")
if async_sched or async_saved:
    print(f"Async checkpoints             : scheduled={async_sched}, saved={async_saved}")
print(f"Numerical stability           : skipped_iters={total_skipped}, nan_iters={total_nan}")
# [END hypercomputer_gpu_train_qwen_megatron_slurm_summarize_benchmark]
