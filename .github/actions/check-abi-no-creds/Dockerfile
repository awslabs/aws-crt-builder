ARG BASE_IMAGE=ubuntu:22.04
FROM ${BASE_IMAGE}

ENV DEBIAN_FRONTEND=noninteractive

# Same toolchain as .github/docker-images/ubuntu-22-abi-x64, built from public
# packages on each run so no registry credentials are needed. nh3 sanitizes the
# abi-compliance-checker report in report.py.
RUN apt-get update -qq \
    && apt-get -y install --no-install-recommends \
    git curl sudo ca-certificates \
    python3 python3-dev python3-pip \
    build-essential cmake \
    abi-compliance-checker abi-dumper universal-ctags \
    software-properties-common \
    && python3 -m pip install --no-cache-dir setuptools nh3 \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*
