#!/bin/bash
# Stage 6 (container, optional): cross-build llama.cpp with CUDA for the Nano's GPU (sm_53) on the x86 PC.
# The same build takes about 3 hours on the Nano's four A57 cores (scripts/on-board/build-llama.sh).
#
# How: nvcc is a host tool, so the x86-64 nvcc (NVIDIA's cuda_nvcc redistributable, SHA-256 pinned) compiles the
# device code for sm_53 and an aarch64 g++ 13 compiles and links the host code. The CUDA headers and libraries
# (including nanoblas's cuBLAS) come from the aarch64 toolkit that the cuda stage installed in /work/rootfs/opt/cuda;
# only the programs in its bin/ and nvvm/bin/ are swapped for their x86-64 versions in a private copy of the tree.
#   in:  /work/rootfs/opt/cuda (cuda stage)        out: /out/llama-cpp-sm53-aarch64.tar.zst (+ /out/llama/); see LLAMA_COMMIT below
set -euo pipefail
R=/work/rootfs; S=/work/cudasrc; W=/work/llama; mkdir -p "$S" "$W" /out
[ -x "$R/opt/cuda/bin/nvcc" ] || { echo "run the rootfs and cuda stages first" >&2; exit 1; }
COMMIT=${LLAMA_COMMIT:-c82b7988662405e595b2ac5ac4bafd2915606db8}   # default: the commit the numbers in docs/BENCHMARKS.md were measured with
# LLAMA_COMMIT=<sha> ./build.sh llama builds another commit (newer model architectures) into /out/llama-<sha8> and leaves the pinned build alone
OUTN=llama; [ -z "${LLAMA_COMMIT:-}" ] || OUTN=llama-${COMMIT:0:8}
HOST_NVCC=cuda_nvcc-linux-x86_64-12.9.86-archive.tar.xz
HOST_NVCC_SHA=7a1a5b652e5ef85c82b721d10672fc9a2dbaab44e9bd3c65a69517bf53998c35   # == NVIDIA's redistrib_12.9.2.json
HOST_NVCC_URL=https://developer.download.nvidia.com/compute/cuda/redist/cuda_nvcc/linux-x86_64/$HOST_NVCC

[ -f "$S/$HOST_NVCC" ] || curl -fL -o "$S/$HOST_NVCC" "$HOST_NVCC_URL"
echo "$HOST_NVCC_SHA  $S/$HOST_NVCC" | sha256sum -c >&2
rm -rf "$W/nvcc-x86" "$W/cuda"; mkdir -p "$W/nvcc-x86"
bsdtar -xf "$S/$HOST_NVCC" -C "$W/nvcc-x86" --strip-components=1

# private copy of the aarch64 toolkit with x86-64 programs
cp -a "$R/opt/cuda" "$W/cuda"
for f in "$W"/nvcc-x86/bin/*; do
  [ -f "$f" ] && [ -f "$W/cuda/bin/$(basename "$f")" ] && [ "$(basename "$f")" != nvcc.profile ] && cp -f "$f" "$W/cuda/bin/"
done
cp -f "$W/nvcc-x86/nvvm/bin/cicc" "$W/cuda/nvvm/bin/cicc"
# CMake looks for the target libraries in targets/<host arch>-linux because nvcc is an x86 binary: point it at the aarch64 ones
ln -sfn sbsa-linux "$W/cuda/targets/x86_64-linux"
"$W/cuda/bin/nvcc" --version | tail -2; file -L "$W/cuda/bin/nvcc" "$W/cuda/lib64/libcudart_static.a" | cut -c1-140

[ -d "$W/llama.cpp/.git" ] || git clone -q https://github.com/ggml-org/llama.cpp "$W/llama.cpp"
git -C "$W/llama.cpp" cat-file -e "$COMMIT^{commit}" 2>/dev/null || git -C "$W/llama.cpp" fetch -q origin "$COMMIT" || git -C "$W/llama.cpp" fetch -q origin
git -C "$W/llama.cpp" checkout -q -f "$COMMIT"
rm -rf "$W/build"
# NO_VMM: the CUDA memory pool built on cuMemMap fails on this driver ("resource already mapped").
# FA off: the flash-attention kernels are not built for this GPU (and take very long to compile).
# NATIVE off + -mcpu=cortex-a57: never tune for the build PC. RPATH: where the libraries are on the Nano.
cmake -S "$W/llama.cpp" -B "$W/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
  -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc-13 -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++-13 \
  -DCMAKE_C_FLAGS=-mcpu=cortex-a57 -DCMAKE_CXX_FLAGS=-mcpu=cortex-a57 -DGGML_NATIVE=OFF \
  -DGGML_CUDA=ON -DGGML_CUDA_NO_VMM=ON -DGGML_CUDA_FA=OFF -DCMAKE_CUDA_ARCHITECTURES=53 \
  -DCMAKE_CUDA_COMPILER="$W/cuda/bin/nvcc" -DCMAKE_CUDA_HOST_COMPILER=aarch64-linux-gnu-g++-13 \
  -DCUDAToolkit_ROOT="$W/cuda" -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=ON \
  -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON '-DCMAKE_INSTALL_RPATH=$ORIGIN:/opt/cuda/lib64' \
  -DCMAKE_EXE_LINKER_FLAGS="-Wl,-rpath-link,$W/cuda/lib64" -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-rpath-link,$W/cuda/lib64"
cmake --build "$W/build" -j"$(nproc)" --target llama-cli llama-bench llama-completion

rm -rf /out/$OUTN; mkdir -p /out/$OUTN
cp -a "$W"/build/bin/llama-cli "$W"/build/bin/llama-bench "$W"/build/bin/llama-completion "$W"/build/bin/*.so* /out/$OUTN/
echo "llama.cpp $COMMIT, cross-built for sm_53 on $(date -u +%F)" > /out/$OUTN/VERSION
file /out/$OUTN/llama-bench | cut -c1-160
tar -C /out -cf - $OUTN | zstd -T0 -3 -f > /out/$OUTN-cpp-sm53-aarch64.tar.zst
echo "llama stage done:"; ls -la /out/$OUTN /out/$OUTN-cpp-sm53-aarch64.tar.zst
