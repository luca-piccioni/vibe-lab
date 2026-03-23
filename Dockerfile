# syntax=docker/dockerfile:1
FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive
RUN rm -f /etc/apt/apt.conf.d/docker-clean && \
	echo 'Binary::apt::APT::Keep-Downloaded-Packages "true";' > /etc/apt/apt.conf.d/keep-cache

RUN \
	--mount=target=/var/lib/apt/lists,type=cache,sharing=locked \
	--mount=target=/var/cache/apt,type=cache,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    cmake \
    cmake-curses-gui \
    ninja-build \
    git \
    pkg-config \
    gdb \
    gdbserver \
    valgrind \
    lldb \
    lld \
    ccache \
    cloc \
    exuberant-ctags \
    universal-ctags \
    cppcheck \
    clang-format \
    clang-tidy \
    clang-tools \
    doxygen \
    graphviz \
    flex \
    bison \
    make \
    patch \
    diffutils \
    time \
    strace \
    ltrace \
    sysstat \
    lsof \
    net-tools \
    iproute2 \
    tcpdump \
    wireshark-common \
    htop \
    iotop \
    nmon \
    sysbench \
    python3-pip \
    python3-venv \
    libgl1-mesa-dev \
    libglu1-mesa-dev \
    libglfw3-dev \
    libglew-dev \
    libglm-dev \
    libgtest-dev \
    libsqlite3-dev \
    libcurl4-openssl-dev \
    libssl-dev \
    libboost-all-dev \
    libjsoncpp-dev \
    libyaml-cpp-dev \
    libzmq3-dev \
    libuv1-dev \
    libpthread-stubs0-dev \
    libncurses5-dev \
    libncurses++-dev \
    libffi-dev \
    liblz4-dev \
    libzstd-dev \
    libarchive-dev \
    libbz2-dev \
    libpng-dev \
    libjpeg-dev \
    libtiff-dev \
    libopenblas-dev \
    libeigen3-dev \
    libspdlog-dev \
    libfmt-dev \
    nlohmann-json3-dev \
    mesa-utils \
    xvfb \
    ca-certificates \
    curl \
    wget \
    unzip \
    zip \
    tar \
    file \
    jq \
    ripgrep \
    tree \
    docker.io \
    && rm -rf /var/lib/apt/lists/*

RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m pip install --no-cache-dir \
    pip setuptools wheel \
    pytest pytest-cov pytest-mock pytest-asyncio pytest-timeout \
    flake8 isort \
    requests httpx aiohttp \
    ipython \
    rich tqdm tabulate \
    pyyaml toml \
    protobuf grpcio

# Set environment variables for NVIDIA Container Toolkit
ENV NVIDIA_VISIBLE_DEVICES all
ENV NVIDIA_DRIVER_CAPABILITIES graphics,utility,compute

WORKDIR /workspace
CMD ["/bin/bash"]
