#!/bin/bash
# Stage 4 (privileged container): add CUDA 12.9, gcc-13 and nanoblas to /work/rootfs.
#   CUDA archives come from NVIDIA's redist server (SHA-256 pinned by the upstream PKGBUILD), never stored here.
set -euo pipefail
R=/work/rootfs; PK=/src/packaging; S=/work/cudasrc; mkdir -p "$S"
[ -d "$R/etc" ] || { echo "run the rootfs stage first" >&2; exit 1; }
mount -t proc proc "$R/proc"; mount -t sysfs sys "$R/sys"; mount --bind /dev "$R/dev"; mount --bind /dev/pts "$R/dev/pts"
trap 'umount -l $R/dev/pts $R/dev $R/sys $R/proc 2>/dev/null || true' EXIT
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod +x "$R/usr/sbin/policy-rc.d"
ch() { chroot "$R" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"; }
ch apt-get update
ch apt-get install -y --no-install-recommends gcc-13 g++-13 build-essential

# --- cuda-nano: reuse the upstream PKGBUILD's prepare()/package(), downloading and checksumming its sources ---
cd $PK/cuda-nano
source ./PKGBUILD
i=0
for s in "${source[@]}"; do
  if [[ $s == http* ]]; then
    f=$S/$(basename "$s")
    [ -f "$f" ] || curl -fL -o "$f" "$s"
    echo "${sha256sums[$i]}  $f" | sha256sum -c >&2
    bsdtar -xf "$f" -C "$S"   # always re-extract: overwrites files the patch in prepare() touched, so a re-run is repeatable
  else
    cp "$PK/cuda-nano/$s" "$S/"; echo "${sha256sums[$i]}  $S/$s" | sha256sum -c >&2
  fi
  i=$((i+1))
done
srcdir=$S pkgdir=$R pkgname=cuda-nano; cd "$S"
rm -rf "$R/opt/cuda"   # this stage's own output: package() cannot run twice over it (its ln -s fails on the existing link)
prepare; package
cat > "$R/etc/profile.d/cuda.sh" <<'EOT'
# CUDA toolkit (cuda-nano)
export CUDA_PATH=/opt/cuda
case ":$PATH:" in *:/opt/cuda/bin:*) ;; *) export PATH="$PATH:/opt/cuda/bin" ;; esac
# nvcc's C++ front end supports host headers up to GCC 13
export NVCC_CCBIN=/usr/bin/g++-13
EOT

# NVML header only (no library: nothing to talk to on a Tegra). llama.cpp includes nvml.h unconditionally.
NV=cuda_nvml_dev-linux-sbsa-12.9.79-archive.tar.xz
[ -f "$S/$NV" ] || curl -fL -o "$S/$NV" https://developer.download.nvidia.com/compute/cuda/redist/cuda_nvml_dev/linux-sbsa/$NV
echo "e97e668ead7ebc1fb7e93ffe303019660d0119c4e4d0e8ef26ce012bbbea9b34  $S/$NV" | sha256sum -c >&2
t=$(mktemp -d); tar -xf "$S/$NV" -C "$t" --strip-components=1
install -Dm644 "$t/include/nvml.h" "$R/opt/cuda/targets/sbsa-linux/include/nvml.h"; rm -rf "$t"
ch ldconfig

# --- nanoblas: the cuBLAS subset for sm_53, built inside the chroot (aarch64, under emulation) ---
# files/nanoblas-ext/ adds to it (gemv, dot, double GEMM, TRSM, SgemmEx, a working cublasLtMatmul with bias/ReLU/GELU epilogues,
# and "not supported" stubs for the other cuBLAS functions PyTorch references); see docs/CUDA-LIBRARIES.md
X=/repo/files/nanoblas-ext
rm -rf "$R/tmp/nb" && mkdir -p "$R/tmp/nb" && cd "$R/tmp/nb"
cp $PK/nanoblas/include/*.h $PK/nanoblas/src/* $PK/nanoblas/tests/gemm_test.cu $PK/nanoblas/LICENSE .
mkdir include && cp ./*.h include/
cp $X/include/*.h include/ && cp $X/include/*.h .   # nanoblas-ext's cublas_v2.h and cublasLt.h replace the upstream ones (also the copies next to the sources, which quoted includes find first)
cp $X/nanoblas_ext.cu $X/nanoblaslt.cu $X/nanoblas_unsupported.c /repo/tests/nanoblas-ext/ext_test.cu .
NVCC="/opt/cuda/bin/nvcc -ccbin /usr/bin/g++-13 -O3 -std=c++17 -gencode arch=compute_53,code=sm_53 -Xcompiler -fPIC,-fvisibility=hidden -cudart shared"
ch bash -c "cd /tmp/nb && gcc -O2 -fPIC -fvisibility=hidden -c -Iinclude -I/opt/cuda/include nanoblas_unsupported.c -o unsupported.o \
 && $NVCC -Iinclude -I. -shared -Xlinker -soname=libcublas.so.12 -o libcublas.so.0.1.0 nanoblas_ext.cu unsupported.o \
 && ln -sf libcublas.so.0.1.0 libcublas.so.12 \
 && $NVCC -Iinclude -shared -Xlinker -soname=libcublasLt.so.12 -o libcublasLt.so.0.1.0 nanoblaslt.cu -L. -l:libcublas.so.12 \
 && ln -sf libcublasLt.so.0.1.0 libcublasLt.so.12 \
 && $NVCC -Iinclude -o gemm_test gemm_test.cu -L. -l:libcublas.so.12 \
 && $NVCC -Iinclude -o ext_test ext_test.cu -L. -l:libcublas.so.12 -l:libcublasLt.so.12"
T=$R/opt/cuda/targets/sbsa-linux
install -Dm755 libcublas.so.0.1.0 "$T/lib/libcublas.so.0.1.0"
install -Dm755 libcublasLt.so.0.1.0 "$T/lib/libcublasLt.so.0.1.0"
ln -sf libcublas.so.0.1.0 "$T/lib/libcublas.so.12"; ln -sf libcublas.so.12 "$T/lib/libcublas.so"
ln -sf libcublasLt.so.0.1.0 "$T/lib/libcublasLt.so.12"; ln -sf libcublasLt.so.12 "$T/lib/libcublasLt.so"
install -Dm644 -t "$T/include" include/cublas_api.h include/cublas_v2.h include/cublas_ext.h include/cublasLt.h
install -Dm755 gemm_test "$R/usr/lib/nanoblas/gemm_test"
install -Dm755 ext_test "$R/usr/lib/nanoblas/ext_test"
install -Dm644 LICENSE "$R/usr/share/doc/nanoblas/LICENSE"
cd /; rm -rf "$R/tmp/nb"
ch ldconfig
ch /opt/cuda/bin/nvcc --version | tail -3
ch apt-get clean; rm -rf "$R"/var/lib/apt/lists/* "$R"/tmp/* "$R/usr/sbin/policy-rc.d"
umount -l "$R/dev/pts" "$R/dev" "$R/sys" "$R/proc"; trap - EXIT
tar --numeric-owner -C "$R" -cf - . | zstd -T0 -3 -f > /out/rootfs.tar.zst
ls -la /out/rootfs.tar.zst; du -sh "$R/opt/cuda"
