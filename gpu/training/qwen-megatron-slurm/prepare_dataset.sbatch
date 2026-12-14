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

# [START hypercomputer_gpu_train_qwen_megatron_slurm_prepare_dataset_sbatch]
#SBATCH --job-name=qwen3-30b-a3b-data-prep
#SBATCH --dependency=singleton
#SBATCH --partition=a4high
#SBATCH --nodes=1
#SBATCH --ntasks-per-node=1
#SBATCH --gpus-per-node=8
#SBATCH --exclusive
#SBATCH --mem=0
#SBATCH --time=02:00:00
#SBATCH --output=%x-%j.out
set -euo pipefail
export WORK_DIR="${HOME}/qwen3-30b-a3b"
export CONTAINER_URI="docker://nvcr.io#nvidia/nemo:26.08.01"
export CONTAINER_SQSH="${WORK_DIR}/images/nemo-26.08.01.sqsh"
TMP_SQSH="${CONTAINER_SQSH}.tmp.${SLURM_JOB_ID}"
trap 'rm -f "${TMP_SQSH}"' EXIT
mkdir -p "${WORK_DIR}/images" "${WORK_DIR}/tokenizer" "${WORK_DIR}/dataset" \
         "${WORK_DIR}/data-cache" "${WORK_DIR}/checkpoints" "${WORK_DIR}/tb-logs"
# Stripe dataset and checkpoint directories across all Managed Lustre OSTs
# so every GPU host streams IndexedDataset shards and flushes/loads torch_dist
# checkpoints in parallel at full aggregate Lustre throughput.
echo "=== Managed Lustre capacity (lfs df -h) ==="
lfs df -h "${HOME}"
lfs setstripe -c -1 -S 4m "${WORK_DIR}/dataset"
lfs setstripe -c -1 -S 16m "${WORK_DIR}/checkpoints"
echo "=== Directory stripe layouts (lfs getstripe -d) ==="
lfs getstripe -d "${WORK_DIR}/dataset" "${WORK_DIR}/checkpoints"
for dir in "${WORK_DIR}/dataset" "${WORK_DIR}/checkpoints"; do
  dir_stripe="$(lfs getstripe -d -c "${dir}" | awk '{print $NF}')"
  if [[ "${dir_stripe}" != "-1" && "${dir_stripe}" != "65535" ]]; then
    echo "ERROR: expected default stripe_count=-1 on ${dir}, got '${dir_stripe}'" >&2
    exit 1
  fi
done
# 1. Atomically import the pinned NVIDIA NeMo 26.08.01 container once into a squashfs archive
#    on Managed Lustre so interrupted imports never leave a partial .sqsh artifact.
if [[ ! -s "${CONTAINER_SQSH}" ]]; then
  echo "Importing ${CONTAINER_URI} to ${CONTAINER_SQSH}..."
  rm -f "${TMP_SQSH}"
  srun --ntasks=1 --cpus-per-task="${SLURM_CPUS_ON_NODE}" \
    enroot import --output "${TMP_SQSH}" "${CONTAINER_URI}"
  mv -f "${TMP_SQSH}" "${CONTAINER_SQSH}"
fi
ls -lh "${CONTAINER_SQSH}"
# 2. Download the public Qwen/Qwen3-30B-A3B tokenizer and tokenize 100,000 C4 documents.
srun --ntasks=1 --cpus-per-task="${SLURM_CPUS_ON_NODE}" \
  --container-image="${CONTAINER_SQSH}" \
  --container-mounts="${HOME}:${HOME},/mnt/localssd:/mnt/localssd" \
  --container-writable \
  bash -c '
    set -euo pipefail
    /sbin/ldconfig 2>/dev/null || true
    export LD_LIBRARY_PATH="/usr/lib/$(uname -m)-linux-gnu:${LD_LIBRARY_PATH:-}"
    cd "${WORK_DIR}"
    if [[ -s dataset/c4_qwen3_text_document.bin && \
          -s dataset/c4_qwen3_text_document.idx && \
          -s tokenizer/tokenizer.json && \
          -s tokenizer/config.json ]]; then
      echo "Tokenized C4 dataset and Qwen3-30B-A3B tokenizer already exist in ${WORK_DIR}:"
      ls -lh tokenizer dataset
      exit 0
    fi
    SCRATCH="/mnt/localssd/${USER}/qwen3-30b-a3b-prep-${SLURM_JOB_ID}"
    TMP_BIN="${WORK_DIR}/dataset/c4_qwen3_text_document.bin.tmp.${SLURM_JOB_ID}"
    TMP_IDX="${WORK_DIR}/dataset/c4_qwen3_text_document.idx.tmp.${SLURM_JOB_ID}"
    TMP_TOK="${WORK_DIR}/tokenizer.tmp.${SLURM_JOB_ID}"
    cleanup() {
      python3 -c "import shutil, sys; [shutil.rmtree(p, ignore_errors=True) for p in sys.argv[1:]]" "${SCRATCH}" "${TMP_TOK}"
      rm -f "${TMP_BIN}" "${TMP_IDX}"
    }
    trap cleanup EXIT
    mkdir -p "${SCRATCH}/tokenizer"
    echo "Downloading public Qwen/Qwen3-30B-A3B Hugging Face tokenizer and config..."
    python3 - "${SCRATCH}/tokenizer" <<'\''PYEOF'\''
import sys
from transformers import AutoConfig, AutoTokenizer
out_dir = sys.argv[1]
tok = AutoTokenizer.from_pretrained("Qwen/Qwen3-30B-A3B")
tok.save_pretrained(out_dir)
cfg = AutoConfig.from_pretrained("Qwen/Qwen3-30B-A3B")
cfg.save_pretrained(out_dir)
print("Saved Qwen3-30B-A3B tokenizer + config with vocab size:", len(tok))
PYEOF
    echo "Downloading public C4 English shard (c4-train.00000-of-01024.json.gz) to local NVMe scratch..."
    curl -fL --retry 3 \
      "https://huggingface.co/datasets/allenai/c4/resolve/main/en/c4-train.00000-of-01024.json.gz" \
      -o "${SCRATCH}/c4.json.gz"
    gzip -dc "${SCRATCH}/c4.json.gz" > "${SCRATCH}/c4_full.jsonl"
    head -n 100000 "${SCRATCH}/c4_full.jsonl" > "${SCRATCH}/c4_en_100k.jsonl"
    unlink "${SCRATCH}/c4.json.gz"
    unlink "${SCRATCH}/c4_full.jsonl"
    PREPROCESS_SCRIPT="/opt/Megatron-Bridge/3rdparty/Megatron-LM/tools/preprocess_data.py"
    MEGATRON_DIR="/opt/Megatron-Bridge/3rdparty/Megatron-LM"
    if [[ -d "${MEGATRON_DIR}/megatron/core/datasets" ]]; then
      make -C "${MEGATRON_DIR}/megatron/core/datasets" >/dev/null 2>&1 || true
    fi
    export PYTHONPATH="${MEGATRON_DIR}:${PYTHONPATH:-}"
    echo "Tokenizing 100,000 C4 documents on local NVMe using ${PREPROCESS_SCRIPT}..."
    python3 "${PREPROCESS_SCRIPT}" \
      --input "${SCRATCH}/c4_en_100k.jsonl" \
      --output-prefix "${SCRATCH}/c4_qwen3" \
      --tokenizer-type HuggingFaceTokenizer \
      --tokenizer-model "${SCRATCH}/tokenizer" \
      --json-keys text \
      --append-eod \
      --workers 32 \
      --log-interval 25000
    echo "Persisting tokenizer and IndexedDataset (.bin/.idx) atomically into OST-striped Managed Lustre..."
    mkdir -p "${TMP_TOK}"
    cp -a "${SCRATCH}/tokenizer/." "${TMP_TOK}/"
    sync
    for f in "${TMP_TOK}"/*; do
      base="$(basename "${f}")"
      [[ "${base}" == "tokenizer.json" || "${base}" == "config.json" ]] && continue
      mv -f "${f}" "${WORK_DIR}/tokenizer/${base}"
    done
    mv -f "${TMP_TOK}/tokenizer.json" "${WORK_DIR}/tokenizer/tokenizer.json"
    mv -f "${TMP_TOK}/config.json" "${WORK_DIR}/tokenizer/config.json"
    rmdir "${TMP_TOK}"
    # Copy into temporary files inside dataset/ first so they inherit dataset/ OST striping,
    # then atomically rename into place after data is flushed.
    cp -f "${SCRATCH}/c4_qwen3_text_document.bin" "${TMP_BIN}"
    cp -f "${SCRATCH}/c4_qwen3_text_document.idx" "${TMP_IDX}"
    sync
    mv -f "${TMP_BIN}" "${WORK_DIR}/dataset/c4_qwen3_text_document.bin"
    mv -f "${TMP_IDX}" "${WORK_DIR}/dataset/c4_qwen3_text_document.idx"
    sync
    ls -lh "${WORK_DIR}/tokenizer" "${WORK_DIR}/dataset"
  '
echo "=== Dataset file striping on Managed Lustre (lfs getstripe) ==="
DATASET_BIN="${WORK_DIR}/dataset/c4_qwen3_text_document.bin"
EXPECTED_OSTS="$(lfs df "${HOME}" | { grep -c '\[OST:' || [[ $? -eq 1 ]]; })"
ACTUAL_STRIPES="$(lfs getstripe -c "${DATASET_BIN}" | tr -d '[:space:]')"
echo "${DATASET_BIN}: stripe_count=${ACTUAL_STRIPES} (expected ${EXPECTED_OSTS} OSTs) stripe_size=$(lfs getstripe -S "${DATASET_BIN}") size=$(du -h "${DATASET_BIN}" | cut -f1)"
if [[ "${EXPECTED_OSTS}" -le 0 || "${ACTUAL_STRIPES}" != "${EXPECTED_OSTS}" ]]; then
  echo "ERROR: expected ${DATASET_BIN} to be striped across all ${EXPECTED_OSTS} OSTs, got stripe_count=${ACTUAL_STRIPES}" >&2
  exit 1
fi
echo "Dataset preparation complete."
# [END hypercomputer_gpu_train_qwen_megatron_slurm_prepare_dataset_sbatch]
