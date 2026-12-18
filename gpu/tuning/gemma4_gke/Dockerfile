# [START hypercomputer_gpu_tune_gemma4_gke_dockerfile]
FROM nvidia/cuda:12.8.1-cudnn-devel-ubuntu24.04
RUN apt-get update && \
    apt-get -y install python3 python3-dev gcc python3-pip \
        python3-venv git curl vim && \
    rm -rf /var/lib/apt/lists/*
RUN python3 -m venv /opt/venv
ENV PATH="/opt/venv/bin:/usr/local/nvidia/bin:$PATH"
ENV LD_LIBRARY_PATH="/usr/local/nvidia/lib64:$LD_LIBRARY_PATH"
RUN pip3 install setuptools==84.2.1 wheel==0.48.0 packaging==26.4 ninja==1.13.2
RUN pip3 install torch==2.11.0+cu128 torchvision==0.26.0+cu128 torchaudio==2.11.0+cu128 \
    --index-url https://download.pytorch.org/whl/cu128
RUN pip3 install \
    transformers==5.27.1 \
    datasets==5.2.0 \
    accelerate==1.16.0 \
    evaluate==0.4.5 \
    bitsandbytes==0.46.1 \
    trl==1.20.0 \
    peft==0.22.0 \
    tensorboard==2.20.0 \
    protobuf==6.31.1 \
    sentencepiece==0.2.0
COPY finetune.py /finetune.py
COPY accel_fsdp_gemma4_config.yaml /accel_fsdp_gemma4_config.yaml
CMD ["accelerate", "launch", "--config_file", "accel_fsdp_gemma4_config.yaml", "finetune.py"]
# [END hypercomputer_gpu_tune_gemma4_gke_dockerfile]
