#!/bin/bash
# Stage 2 (container): cross-build NVIDIA's nvgpu + nvmap (L4T R36, ported to mainline 7.2 by the
# upstream project) as out-of-tree modules against the kernel tree from stage 1.
#   out: /out/modules/{nvgpu,nvmap}.ko
set -euo pipefail
P=/src/packaging/nvgpu-nano
W=/work/nvgpu; mkdir -p "$W" /out/modules; cd "$W"
KDIR=/work/kernel/linux-7.2
[ -f "$KDIR/.config" ] || { echo "run the kernel stage first" >&2; exit 1; }
# pinned by the upstream PKGBUILD (_nvgpu / _nvoot)
NVGPU=$(sed -n 's/^_nvgpu=//p' "$P/PKGBUILD")
NVOOT=$(sed -n 's/^_nvoot=//p' "$P/PKGBUILD")

clone() { [ -d "$1" ] || git clone -q "https://github.com/Kristianaaron/$1.git"; git -C "$1" fetch -q origin 2>/dev/null || true
          git -C "$1" checkout -q -f "$2"; git -C "$1" reset -q --hard "$2"; }
clone linux-nvgpu "$NVGPU"
clone linux-nv-oot "$NVOOT"
# carried by the upstream package until it is in the fork: GPC clock registered without a device
git -C linux-nvgpu apply "$P/0001-nvgpu-gm20b-register-the-GPC-clock-without-a-device.patch"

export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
conf=$W/conftest; oot=$W/linux-nv-oot
# 1. conftest probes the kernel API. CC must be the cross compiler: the probe Makefile defaults to
#    "cc" (the x86 host compiler), which makes every probe fail and the later build error out.
rm -rf "$conf" && mkdir -p "$conf/nvidia"
cp -a "$oot/scripts/conftest/." "$conf/nvidia/"
make -j"$(nproc)" CC=${CROSS_COMPILE}gcc -C "$KDIR" src="$conf/nvidia" obj="$conf/nvidia" \
  NV_KERNEL_SOURCES="$KDIR" NV_KERNEL_OUTPUT="$KDIR" -f "$conf/nvidia/Makefile" > "$W/conftest.log" 2>&1

# 2. nvmap (no NvSciIpc: Tegra210 has no IVC)
make -j"$(nproc)" -C "$KDIR" M="$oot/drivers/video/tegra/nvmap" CONFIG_TEGRA_OOT_MODULE=m NVMAP_CONFIG_SCIIPC=n \
  srctree.nvidia-oot="$oot" srctree.nvconftest="$conf" KCFLAGS="-I$conf -I$oot/include" modules

# 3. nvgpu, minus what mainline Tegra210 lacks (host1x-next, nvmap-next, VPR, Tegra234 mc-utils, NVMEM fuses)
make -j"$(nproc)" -C "$KDIR" M="$W/linux-nvgpu/drivers/gpu/nvgpu" CONFIG_TEGRA_OOT_MODULE=m \
  srctree.nvidia="$oot" srctree.nvconftest="$conf" \
  CONFIG_TEGRA_HOST1X_NEXT= CONFIG_TEGRA_NVMAP_NEXT= CONFIG_NVGPU_VPR= CONFIG_NVGPU_TEGRA_MC_UTILS= \
  CONFIG_NVGPU_NVMEM_FUSE=n modules

cp "$oot/drivers/video/tegra/nvmap/nvmap.ko" "$W/linux-nvgpu/drivers/gpu/nvgpu/nvgpu.ko" /out/modules/
echo "nvgpu stage done:"; ls -la /out/modules
