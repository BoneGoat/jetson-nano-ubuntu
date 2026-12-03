#!/bin/bash
# Stage 7 (container, optional): cross-build NVIDIA's NeMo-Speech.cpp (speech recognition with CUDA for sm_53, plus the
# local HTTP server) on the x86 PC. Runs Parakeet-TDT-0.6B-v3 and the other models the project supports.
#   in:  /work/llama/cuda (private CUDA toolkit made by the llama stage)     out: /out/nemo-speech-sm53-aarch64.tar.zst
# Same method as 60-llama.sh: x86 nvcc compiles the sm_53 device code, aarch64 g++ 13 the host code.
set -euo pipefail
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
W=/work/llama; N=/work/nemo-speech; mkdir -p "$N" /out
[ -x "$W/cuda/bin/nvcc" ] || { echo "run the rootfs, cuda and llama stages first" >&2; exit 1; }
COMMIT=${NEMO_SPEECH_COMMIT:-abb0523d8c9cd47737ebf0f6cbe389e5537ff0f8}     # 0.3.1; the commit the numbers in docs/PARAKEET-ASR.md were measured with
SP_COMMIT=31646a467d2051eb904e0b45de3a73e91fe1c1e3                         # SentencePiece, the commit NeMo-Speech.cpp's own script uses

[ -d "$N/src/.git" ] || git clone -q --filter=blob:none --no-checkout https://github.com/NVIDIA/NeMo-Speech.cpp "$N/src"
git -C "$N/src" fetch -q origin "$COMMIT" 2>/dev/null || git -C "$N/src" fetch -q origin
git -C "$N/src" checkout -q -f "$COMMIT"
git -C "$N/src" submodule update -q --init --depth 1 llama.cpp third_party/cpp-httplib

CC=aarch64-linux-gnu-gcc-13; CXX=aarch64-linux-gnu-g++-13
TC="-DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_C_COMPILER=$CC -DCMAKE_CXX_COMPILER=$CXX"
FL="-DCMAKE_C_FLAGS=-mcpu=cortex-a57 -DCMAKE_CXX_FLAGS=-mcpu=cortex-a57"

# SentencePiece as a static aarch64 archive (the project looks for it under NEMO_SPEECH_DEPENDENCY_PREFIX)
DEPS=$N/deps
if [ ! -f "$DEPS/sentencepiece/lib/libsentencepiece.a" ]; then
  [ -d "$N/sp-src/.git" ] || git clone -q --filter=blob:none --no-checkout https://github.com/google/sentencepiece.git "$N/sp-src"
  git -C "$N/sp-src" fetch -q --depth 1 origin "$SP_COMMIT"; git -C "$N/sp-src" checkout -q "$SP_COMMIT"
  cmake -G Ninja -S "$N/sp-src" -B "$N/sp-build" -DCMAKE_BUILD_TYPE=Release $TC $FL \
    -DSPM_BUILD_TEST=OFF -DSPM_ENABLE_SHARED=OFF -DSPM_ENABLE_TCMALLOC=OFF
  cmake --build "$N/sp-build" --target sentencepiece-static -j"$(nproc)"
  install -d "$DEPS/sentencepiece/lib" "$DEPS/sentencepiece/include"
  install -m644 "$N/sp-build/src/libsentencepiece.a" "$DEPS/sentencepiece/lib/"
  install -m644 "$N/sp-src/src/sentencepiece_processor.h" "$DEPS/sentencepiece/include/"
fi

# GGML_CUDA_NO_VMM / GGML_CUDA_FA=OFF / sm_53: the same settings as the llama.cpp build (60-llama.sh).
# GGML_CPU_ARM_ARCH=armv8-a: the Cortex-A57 has no dot-product or fp16 arithmetic extensions.
cd "$N/src"
rm -rf build/cuda-server
cmake --preset cuda-server $TC $FL -DGGML_NATIVE=OFF -DGGML_CPU_ARM_ARCH=armv8-a \
  -DNEMO_SPEECH_DEPENDENCY_PREFIX="$DEPS" -DNEMO_SPEECH_BUILD_TOOLS=OFF \
  -DGGML_CUDA_NO_VMM=ON -DGGML_CUDA_FA=OFF -DCMAKE_CUDA_ARCHITECTURES=53 \
  -DCMAKE_CUDA_COMPILER="$W/cuda/bin/nvcc" -DCMAKE_CUDA_HOST_COMPILER=aarch64-linux-gnu-g++-13 -DCUDAToolkit_ROOT="$W/cuda" \
  -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$ORIGIN:/opt/cuda/lib64' \
  -DCMAKE_EXE_LINKER_FLAGS="-Wl,-rpath-link,$W/cuda/lib64" -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-rpath-link,$W/cuda/lib64"
cmake --build --preset cuda-server -j"$(nproc)"

rm -rf /out/nemo-speech; mkdir -p /out/nemo-speech
cp -a build/cuda-server/bin/. /out/nemo-speech/
echo "NeMo-Speech.cpp $COMMIT, cross-built for sm_53 on $(date -u +%F)" > /out/nemo-speech/VERSION
file -L /out/nemo-speech/nemo-speech | cut -c1-160
tar -C /out -cf - nemo-speech | zstd -T0 -3 -f > /out/nemo-speech-sm53-aarch64.tar.zst
echo "nemo-speech stage done:"; ls -la /out/nemo-speech-sm53-aarch64.tar.zst
