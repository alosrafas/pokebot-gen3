FROM debian:bookworm

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    cmake \
    curl \
    desktop-file-utils \
    file \
    fonts-dejavu-core \
    git \
    libffi-dev \
    libpng-dev \
    libportaudio2 \
    libsdl2-dev \
    libasound2 \
    ninja-build \
    patchelf \
    pkg-config \
    python3 \
    python3-cffi \
    python3-dev \
    python3-pip \
    python3-setuptools \
    python3-tk \
    python3-venv \
    squashfs-tools \
    wget \
    zlib1g-dev \
    zsync \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace
