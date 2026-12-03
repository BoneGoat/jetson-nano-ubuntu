# Build environment for the Jetson Nano Ubuntu 26.04 image (x86_64 host, aarch64 cross toolchain).
FROM ubuntu:26.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu libc6-dev-arm64-cross \
    bc bison flex libssl-dev libelf-dev libncurses-dev libdw-dev dwarves device-tree-compiler \
    debootstrap arch-test libarchive-tools kmod cpio rsync xz-utils zstd git curl ca-certificates \
    python3 perl debhelper-compat dpkg-dev fakeroot lz4 file e2fsprogs gdisk \
    cmake ninja-build gcc-13-aarch64-linux-gnu g++-13-aarch64-linux-gnu \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /work
