#!/bin/bash
# Stage 5 (privileged container): turn /work/rootfs into the flashable image.
#   in : /work/rootfs, /out/dtb (stage 1)   out: /out/jetson-nano-ubuntu-26.04.img(.xz), SHA256SUMS
set -euo pipefail
R=/work/rootfs; KV=7.2.11-nano
IMG=/out/jetson-nano-ubuntu-26.04.img
SIZE_MIB=6656; START=2048          # fits "8 GB" cards; grown to the whole card on first boot
[ -f "$R/boot/initrd.img-$KV" ] || { echo "run the rootfs stage first" >&2; exit 1; }
[ -x "$R/opt/cuda/bin/nvcc" ] || { echo "run the cuda stage first" >&2; exit 1; }

# --- boot files (/boot of the root filesystem; the bootloader reads them from the same partition) ---
install -m644 "$R/boot/Image-$KV" "$R/boot/Image"
A02=tegra210-p3450-0000-nano.dtb; B01=tegra210-p3448-0002-p3449-0000-b00.dtb
rm -f "$R"/boot/*.dtb; rm -rf "$R/boot/dtb"
install -m644 /out/dtb/$A02 "$R/boot/$A02"; install -m644 /out/dtb/$B01 "$R/boot/$B01"
# some bootloader paths look up a per-board vendor name instead of the FDT line: provide those too
install -m644 /out/dtb/$A02 "$R/boot/kernel_tegra210-p3448-0000-p3449-0000-a02.dtb"
install -m644 /out/dtb/$B01 "$R/boot/kernel_tegra210-p3448-0000-p3449-0000-b00.dtb"
install -d "$R/boot/dtb"
install -m644 /out/dtb/$A02 "$R/boot/dtb/kernel_tegra210-p3448-0000-p3449-0000-a02.dtb"
install -m644 /out/dtb/$B01 "$R/boot/dtb/kernel_tegra210-p3448-0000-p3449-0000-b00.dtb"
ARGS='${cbootargs} root=LABEL=JETSON rw rootwait rootfstype=ext4 console=ttyS0,115200n8 console=tty0 net.ifnames=0 video=HDMI-A-1:1280x720@60e loglevel=4 panic=10 hung_task_panic=1 softlockup_panic=1 reserve_mem=1M:4096:oops ramoops.mem_name=oops ramoops.record_size=0x40000 clk_ignore_unused pd_ignore_unused'
mkdir -p "$R/boot/extlinux"
cat > "$R/boot/extlinux/extlinux.conf" <<EOT
TIMEOUT 50
DEFAULT cuda-a02
MENU TITLE Jetson Nano - Ubuntu 26.04

LABEL cuda-a02
      MENU LABEL Ubuntu 26.04, A02 dev kit (945-13450-0000-000), CUDA on nvgpu
      LINUX /boot/Image
      INITRD /boot/initrd.img-$KV
      FDT /boot/$A02
      APPEND $ARGS modprobe.blacklist=nouveau nano.mode=cuda

LABEL cuda-b01
      MENU LABEL Ubuntu 26.04, B01 dev kit (-100), CUDA on nvgpu
      LINUX /boot/Image
      INITRD /boot/initrd.img-$KV
      FDT /boot/$B01
      APPEND $ARGS modprobe.blacklist=nouveau nano.mode=cuda

LABEL nouveau-a02
      MENU LABEL Ubuntu 26.04, A02, nouveau (no CUDA, fallback)
      LINUX /boot/Image
      INITRD /boot/initrd.img-$KV
      FDT /boot/$A02
      APPEND $ARGS nouveau.config=NvClkMode=0x07 modprobe.blacklist=nvgpu
EOT

# --- filesystem: the legacy feature set the 2016-era bootloader can read ---
PART_BYTES=$(( (SIZE_MIB*1024*1024) - START*512 - 33*512 ))
PART_BYTES=$(( PART_BYTES / 4096 * 4096 ))
rm -f /tmp/root.img
mke2fs -t ext4 -F -L JETSON -m 1 -O ^metadata_csum,^metadata_csum_seed,^64bit,^orphan_file,^casefold,^encrypt,^quota -d "$R" /tmp/root.img $((PART_BYTES/1024))k
python3 /src/scripts/make-gpt.py --prefix /tmp/gpt --size $((SIZE_MIB*1024*1024)) $START JETSON
rm -f "$IMG"; truncate -s ${SIZE_MIB}M "$IMG"
dd if=/tmp/gpt.head of="$IMG" conv=notrunc 2>/dev/null
dd if=/tmp/root.img of="$IMG" bs=512 seek=$START conv=notrunc 2>/dev/null
dd if=/tmp/gpt.tail of="$IMG" bs=512 seek=$(( SIZE_MIB*1024*1024/512 - 33 )) conv=notrunc 2>/dev/null
e2fsck -fn /tmp/root.img | tail -3
sgdisk -p "$IMG"
rm -f /tmp/root.img
# --- compress and checksum ---
xz -T0 -9e -f -k "$IMG"
( cd /out && sha256sum jetson-nano-ubuntu-26.04.img.xz > SHA256SUMS && cat SHA256SUMS )
ls -la /out/jetson-nano-ubuntu-26.04.img*
