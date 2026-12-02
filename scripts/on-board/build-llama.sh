#!/bin/bash
# Build llama.cpp with CUDA for the Nano's GPU (sm_53), on the Nano. Installed in the image as jetson-build-llama.
# Takes about 3 hours on the Nano's four A57 cores (about 300 CUDA compile steps): run it in tmux or with nohup.
#   usage: jetson-build-llama [source-dir]          result: <source-dir>/build/bin/llama-{bench,cli,completion}
set -euo pipefail
SRC=${1:-$HOME/llama.cpp}
COMMIT=c82b7988662405e595b2ac5ac4bafd2915606db8        # the commit the numbers in docs/BENCHMARKS.md were measured with
export PATH=$PATH:/opt/cuda/bin NVCC_CCBIN=/usr/bin/g++-13

sudo apt-get install -y --no-install-recommends cmake git ninja-build
[ -d "$SRC/.git" ] || git clone https://github.com/ggml-org/llama.cpp "$SRC"
git -C "$SRC" checkout -q "$COMMIT"
cd "$SRC"
# -DGGML_CUDA_NO_VMM=ON: the CUDA memory pool built on cuMemMap fails on this driver ("resource already mapped").
# FA off: the flash-attention kernels are not built for this GPU (and take very long to compile).
# -j3 leaves a core free; the Nano also needs the swap (zram) for the large nvcc steps.
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DGGML_CUDA=ON -DGGML_CUDA_NO_VMM=ON \
  -DCMAKE_CUDA_ARCHITECTURES=53 -DCMAKE_CUDA_COMPILER=/opt/cuda/bin/nvcc -DCMAKE_CUDA_HOST_COMPILER=/usr/bin/g++-13 \
  -DCUDAToolkit_ROOT=/opt/cuda -DGGML_CUDA_FA=OFF -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=ON
cmake --build build -j3 --target llama-cli llama-bench llama-completion
echo "built: $SRC/build/bin"
echo "try:   LD_LIBRARY_PATH=$SRC/build/bin $SRC/build/bin/llama-bench -m model.gguf -ngl 99"
