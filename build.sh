#!/bin/bash
# Build the Jetson Nano Ubuntu 26.04 SD-card image.  Usage: ./build.sh [stage ...]
#   stages: fetch kernel nvgpu dtb rootfs cuda image   (default: all, in that order)
#           llama      cross-build llama.cpp (CUDA, sm_53) on this PC; needs the rootfs and cuda stages; not in the default set
#           asr        cross-build NVIDIA's NeMo-Speech.cpp (speech recognition, CUDA sm_53); needs the llama stage; not in the default set
#           detector   cross-build the Frigate object-detection server (ncnn, Vulkan) into a tarball; independent of the other stages, not in the default set
#           clean      remove work/ (root-owned files, removed through Docker)
# Env: WORK, OUT, SRC override the work, output and upstream-clone directories.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-$HERE/work}; OUT=${OUT:-$HERE/out}; SRC=${SRC:-$HERE/src/jetson-nano-omarchy}
PIN=$(tr -d '[:space:]' < "$HERE/UPSTREAM_COMMIT")
IMG=jetson-nano-build
mkdir -p "$WORK" "$OUT"

die() { echo "error: $*" >&2; exit 1; }
command -v docker >/dev/null || die "docker is required"

fetch() {
  if [ ! -d "$SRC/.git" ]; then
    mkdir -p "$(dirname "$SRC")"
    git clone -q https://github.com/Kristianaaron/jetson-nano-omarchy.git "$SRC"
  fi
  git -C "$SRC" cat-file -e "$PIN^{commit}" 2>/dev/null || git -C "$SRC" fetch -q origin "$PIN" || git -C "$SRC" fetch -q origin
  git -C "$SRC" checkout -q "$PIN"
  echo "upstream pinned at $(git -C "$SRC" rev-parse --short HEAD)"
}

run() { # stage script, privileged?
  local script=$1 priv=${2:-}
  docker run --rm ${priv:+--privileged} ${LLAMA_COMMIT:+-e LLAMA_COMMIT} -v "$WORK":/work -v "$OUT":/out -v "$SRC":/src:ro -v "$HERE":/repo:ro \
    "$IMG" bash "/repo/scripts/$script"
}

need_binfmt() {
  [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] && return 0
  cat >&2 <<EOT
error: no aarch64 emulator is registered with the kernel (binfmt_misc). The rootfs stages run arm64
binaries. Register one (lasts until reboot; changes host kernel state) and re-run:
    docker run --privileged --rm tonistiigi/binfmt --install arm64
EOT
  exit 1
}

stages=("$@"); [ ${#stages[@]} -gt 0 ] || stages=(fetch kernel nvgpu dtb rootfs cuda image)
for s in "${stages[@]}"; do
  case $s in
    clean)  docker run --rm -v "$WORK":/work "$IMG" sh -c 'rm -rf /work/* /work/.[!.]*' 2>/dev/null || rm -rf "$WORK"; ;;
    fetch)  fetch ;;
    kernel) docker build -q -t $IMG "$HERE/docker" >/dev/null; run 10-kernel.sh ;;
    nvgpu)  docker build -q -t $IMG "$HERE/docker" >/dev/null; run 20-nvgpu.sh ;;
    dtb)    docker build -q -t $IMG "$HERE/docker" >/dev/null; run 15-dtb.sh ;;
    rootfs) docker build -q -t $IMG "$HERE/docker" >/dev/null; need_binfmt; run 30-rootfs.sh priv ;;
    cuda)   need_binfmt; run 40-cuda.sh priv ;;
    image)  run 50-image.sh priv ;;
    llama)  docker build -q -t $IMG "$HERE/docker" >/dev/null; run 60-llama.sh ;;
    detector) docker build -q -t $IMG "$HERE/docker" >/dev/null; run 80-detector.sh ;;
    asr)    docker build -q -t $IMG "$HERE/docker" >/dev/null; run 70-nemo-speech.sh ;;
    *) die "unknown stage '$s'" ;;
  esac
done
echo "done. outputs in $OUT"
