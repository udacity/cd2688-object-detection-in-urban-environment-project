# Python 3.11, CUDA 12.2, cuDNN 8.9, TensorFlow 2.15.0
FROM tensorflow/tensorflow:2.15.0-gpu

ARG DEBIAN_FRONTEND=noninteractive

# Install apt dependencies
RUN apt-get update && apt-get install -y \
    build-essential \
    git \
    gpg-agent \
    python3-cairocffi \
    protobuf-compiler \
    python3-pil \
    python3-lxml \
    python3-tk \
    libgl1-mesa-dev \
    wget \
    && rm -rf /var/lib/apt/lists/*

# Pinned Python dependency versions (see constraints.txt)
COPY constraints.txt /tmp/constraints.txt
ENV PIP_CONSTRAINT=/tmp/constraints.txt

RUN python -m pip install 'pip==24.0' 'setuptools<70' wheel
RUN pip install 'protobuf==3.20.3' --force-reinstall
ENV PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION=python

# Copy this version of the model garden into the image.
# The notebook checks out the exact commit this image was tested with.
COPY models/research/object_detection /home/tensorflow/models/research/object_detection

# Compile protobuf configs
RUN (cd /home/tensorflow/models/research/ && protoc object_detection/protos/*.proto --python_out=.)
WORKDIR /home/tensorflow/models/research/

RUN cp object_detection/packages/tf2/setup.py ./
ENV PATH="/home/tensorflow/.local/bin:${PATH}"

# tf-slim 1.1.0 (latest on PyPI, from 2020) calls control_flow_ops.case, which
# TF 2.15 no longer has. Install tf-slim 1.2.0 from the upstream commit that
# fixes this, before the Object Detection API, so its "tf-slim" requirement is
# already satisfied and pip does not pull 1.1.0.
RUN pip install "tf-slim @ git+https://github.com/google-research/tf-slim.git@dbe1d0b0e9d82ecf6307b670f23b45c29b4cb193"

RUN python -m pip install .

ENV TF_CPP_MIN_LOG_LEVEL 3

# Install SageMaker training-toolkit
# 4.9.0 is the last release compatible with protobuf 3.20.x (5.x needs protobuf>=5.28.1)
RUN pip install 'sagemaker-training==4.9.0'

# Fail the build if the Object Detection API cannot import or decode a TFRecord
COPY smoke_test.py /tmp/smoke_test.py
RUN python /tmp/smoke_test.py
