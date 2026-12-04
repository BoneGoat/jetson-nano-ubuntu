#!/bin/bash
# Stage 3 (privileged container): build the Ubuntu 26.04 arm64 rootfs for the Jetson Nano.
#   in : /out/debs (kernel), /out/modules (nvgpu, nvmap), /work/kernel (Image), /src (upstream), /repo/files
#   out: /work/rootfs and /out/rootfs.tar.zst
set -euo pipefail
R=/work/rootfs; DL=/work/dl; mkdir -p "$DL"
SUITE=resolute; MIRROR=http://ports.ubuntu.com/ubuntu-ports
PK=/src/packaging; F=/repo/files
KV=7.2.11-nano

rm -rf "$R"
debootstrap --arch=arm64 --variant=minbase --include=ca-certificates,gnupg "$SUITE" "$R" "$MIRROR"
cat > "$R/etc/apt/sources.list.d/ubuntu.sources" <<EOT
Types: deb
URIs: $MIRROR
Suites: $SUITE $SUITE-updates $SUITE-backports
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: $MIRROR
Suites: $SUITE-security
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOT
rm -f "$R/etc/apt/sources.list"
mount -t proc proc "$R/proc"; mount -t sysfs sys "$R/sys"; mount --bind /dev "$R/dev"; mount --bind /dev/pts "$R/dev/pts"
trap 'umount -l $R/dev/pts $R/dev $R/sys $R/proc 2>/dev/null || true' EXIT
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod +x "$R/usr/sbin/policy-rc.d"
ch() { chroot "$R" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"; }

# One strict install: a package that does not exist must stop the build, not be silently skipped.
ch apt-get update
ch apt-get install -y --no-install-recommends \
  ubuntu-server-minimal systemd-sysv systemd-resolved udev initramfs-tools kmod \
  openssh-server netplan.io sudo iproute2 iputils-ping curl wget nano less \
  e2fsprogs parted cloud-guest-utils u-boot-tools zstd locales tzdata \
  chrony systemd-zram-generator device-tree-compiler python3 i2c-tools gpiod \
  libegl1 libgles2 libgl1 libvulkan1 lm-sensors

# --- firmware not in the kernel image: Tegra USB (the XHCI driver is built in and needs it before root is mounted) and the
#     Realtek NIC. Pinned; if kernel.org's linux-firmware moves on the checksum fails and needs updating here.
FW=https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain
fetch() { # url sha256 -> prints the file
  local f=$DL/$(basename "$1"); [ -f "$f" ] || curl -fsSL -o "$f" "$1"; echo "$2  $f" | sha256sum -c >&2; echo "$f"; }
install -Dm644 "$(fetch $FW/nvidia/tegra210/xusb.bin 941873a6a70993b5c40a608cedc4608c281458c11949092d4bce125b96a92025)" "$R/usr/lib/firmware/nvidia/tegra210/xusb.bin"
install -Dm644 "$(fetch $FW/rtl_nic/rtl8168h-2.fw 0b4beab008e308f28296c13188ee23edfeff7d865e398a7ade170495c8cec7e6)" "$R/usr/lib/firmware/rtl_nic/rtl8168h-2.fw"
install -Dm644 "$(fetch $FW/rtl_nic/rtl8168g-3.fw e4d5e62b0a5a097af34c7aa3c55f634fd5be2c232e02c6b983ebd7e699cb27e9)" "$R/usr/lib/firmware/rtl_nic/rtl8168g-3.fw"

# --- slim initramfs. The Nano's bootloader loads the ramdisk at 0x83200000 and the kernel at 0x84000000, so the
#     initramfs must stay under 14 MiB (limit enforced at 12 MiB below). It has to be configured BEFORE the kernel
#     package is installed, because that install builds it. SD card, ext4 and xhci are built into the kernel.
sed -i 's/^MODULES=.*/MODULES=list/; s/^COMPRESS=.*/COMPRESS=zstd/' "$R/etc/initramfs-tools/initramfs.conf"
grep -q '^COMPRESSLEVEL' "$R/etc/initramfs-tools/initramfs.conf" \
  && sed -i 's/^COMPRESSLEVEL=.*/COMPRESSLEVEL=19/' "$R/etc/initramfs-tools/initramfs.conf" \
  || echo 'COMPRESSLEVEL=19' >> "$R/etc/initramfs-tools/initramfs.conf"
printf 'i2c-tegra\ni2c-tegra-bpmp\n' > "$R/etc/initramfs-tools/modules"      # needed to reach the PMIC/regulators
# mkinitramfs runs every file in the hooks directories, so move the unneeded stock hooks out with dpkg-divert
# (upgrades keep them out); renaming or shadowing them in /etc does not work.
mkdir -p "$R/usr/share/initramfs-tools/hooks-disabled"
for h in bcache btrfs dhcpcd dmsetup fixrtc framebuffer fuse iscsi lvm2 mdadm resume sg3-utils xfs; do
  f=/usr/share/initramfs-tools/hooks/$h
  [ -e "$R$f" ] && ch dpkg-divert --local --rename --divert /usr/share/initramfs-tools/hooks-disabled/$h --add $f >/dev/null
done
cat > "$R/etc/initramfs-tools/hooks/zzz-slim" <<'EOT'
#!/bin/sh
case "$1" in prereqs) echo; exit 0;; esac
rm -f "${DESTDIR}/usr/lib/udev/hwdb.bin" "${DESTDIR}/lib/udev/hwdb.bin"
EOT
chmod +x "$R/etc/initramfs-tools/hooks/zzz-slim"

# --- our kernel + the NVIDIA driver modules ---
cp /out/debs/linux-image-7.2.11-nano_*.deb "$R/tmp/"
ch bash -c 'dpkg -i /tmp/linux-image-7.2.11-nano_*.deb' > /work/kernel-install.log 2>&1 || { tail -30 /work/kernel-install.log; exit 1; }
install -Dm644 /out/modules/nvgpu.ko "$R/lib/modules/$KV/extramodules/nvgpu.ko"
install -Dm644 /out/modules/nvmap.ko "$R/lib/modules/$KV/extramodules/nvmap.ko"
mkdir -p "$R/etc/depmod.d"; echo "search extramodules built-in updates" > "$R/etc/depmod.d/extramodules.conf"
ch depmod -a "$KV"
# raw Image for U-Boot/extlinux
install -Dm644 /work/kernel/linux-7.2/arch/arm64/boot/Image "$R/boot/Image-$KV"
S=$(stat -c %s "$R/boot/initrd.img-$KV"); echo "initramfs: $((S/1024)) KiB"
[ "$S" -lt $((12*1024*1024)) ] || { echo "initramfs is $((S/1024/1024)) MiB, over the 12 MiB limit (see docs/TROUBLESHOOTING.md)" >&2; exit 1; }
file -L "$R/boot/initrd.img-$KV" | grep -qiE "zstd|zstandard" || { echo "initramfs is not zstd compressed (is zstd installed?)" >&2; exit 1; }
LIST=$(zstd -dc "$R/boot/initrd.img-$KV" | cpio -t 2>/dev/null)   # list first: grep -q would SIGPIPE the pipe under pipefail
grep -q 'xusb.bin' <<<"$LIST" || { echo "initramfs lacks the Tegra USB firmware" >&2; exit 1; }
grep -q 'i2c-tegra' <<<"$LIST" || { echo "initramfs lacks i2c-tegra" >&2; exit 1; }

# nvgpu-nano support files (modprobe softdep, udev rules) and the project's board power policy
N=$PK/nvgpu-nano
install -Dm644 $N/nvgpu-nano.conf "$R/usr/lib/modprobe.d/nvgpu-nano.conf"
install -Dm644 $N/70-nvgpu-nano.rules "$R/usr/lib/udev/rules.d/70-nvgpu-nano.rules"
( cd $PK/jetson-nano-board && srcdir=$PWD pkgdir=$R bash -c 'source ./PKGBUILD; package' )
# jetson-nano-emc.service (the project's guarded runtime EMC raise, written in 1600000000 to emc/min_rate) is what
# actually requests 1600 MHz; jetson-emc-dtb below only provides the board's trained tables it needs.
ch systemctl enable jetson-nano-usb-gadget.service jetson-nano-power.service jetson-nano-emc.service

# --- NVIDIA userspace (downloaded from NVIDIA at build time, SHA-256 checked, never stored in this repository) ---
V=36.4.7-20250918154033; POOL=https://repo.download.nvidia.com/jetson/t234/pool/main/n
declare -A SUM=([core]=32d697687db9766b90c021655dc49e62558e7c843a52867c85733c346af283e1 [cuda]=09a153c6e619fa1ad2ba2130ff81c90630d7ac79126f9b7765ca841442cfc8be [3d-core]=b8e79b6a653abcebb3ac21c80dd19e8d1e5c4c1210233d03dd340cd3f1a84c5b)
L=$R/usr/lib/nvidia-l4t; mkdir -p "$L"
for p in core cuda 3d-core; do
  f=$(fetch $POOL/nvidia-l4t-$p/nvidia-l4t-${p}_${V}_arm64.deb ${SUM[$p]})
  t=$(mktemp -d); bsdtar -xf "$f" -C "$t"; bsdtar -xf "$t"/data.tar.* -C "$t"
  cp -a "$t"/usr/lib/aarch64-linux-gnu/nvidia/. "$L/"
  [ "$p" = 3d-core ] && cp -a "$t"/usr/lib/aarch64-linux-gnu/tegra-egl/. "$L/"
  install -Dm644 "$t/usr/share/doc/nvidia-l4t-$p/copyright" "$R/usr/share/doc/nvidia-l4t/copyright.$p"
  rm -rf "$t"
done
rm -f "$L/ld.so.conf" "$L/nvidia.json" "$L/nvidia_icd.json"
echo /usr/lib/nvidia-l4t > "$R/etc/ld.so.conf.d/nvidia-l4t.conf"
# EGL/OpenGL/Vulkan: NVIDIA's own JSON files point at the wrong library for Vulkan and at paths this image does not use.
# The Vulkan driver is exported by libEGL_nvidia (libGLX_nvidia is not a usable Vulkan ICD here); see docs/GRAPHICS.md.
install -Dm644 /repo/files/graphics/10_nvidia.json "$R/usr/share/glvnd/egl_vendor.d/10_nvidia.json"
install -Dm644 /repo/files/graphics/nvidia_icd.json "$R/usr/share/vulkan/icd.d/nvidia_icd.json"
# GM20B GPU firmware from L4T R32.7.6 (real files; the package ships symlinks)
FV=32.7.6-20241104234540
f=$(fetch https://repo.download.nvidia.com/jetson/t210/pool/main/n/nvidia-l4t-firmware/nvidia-l4t-firmware_${FV}_arm64.deb 0404d7ddea8eda64c492f2c4e329c1f92a346d927eaa6926ec47233e70069eff)
t=$(mktemp -d); bsdtar -xf "$f" -C "$t"; bsdtar -xf "$t"/data.tar.* -C "$t"
for x in NETB_img.bin fecs.bin fecs_sig.bin gpccs.bin gpmu_ucode.bin gpmu_ucode_desc.bin gpmu_ucode_image.bin gpu2cde.bin nv_acr_ucode_prod.bin pmu_bl.bin pmu_sig.bin; do
  install -Dm644 "$(readlink -f "$t/lib/firmware/gm20b/$x")" "$R/usr/lib/firmware/gm20b/$x"; done
install -Dm644 "$t/usr/share/doc/nvidia-l4t-firmware/copyright" "$R/usr/share/doc/nvidia-l4t/copyright.firmware"
rm -rf "$t"
ch ldconfig

# --- system configuration ---
echo jetson-nano > "$R/etc/hostname"
printf '127.0.0.1 localhost\n127.0.1.1 jetson-nano\n' > "$R/etc/hosts"
install -Dm600 $F/netplan-wired.yaml "$R/etc/netplan/01-wired.yaml"
echo 'LABEL=JETSON / ext4 rw,relatime 0 1' > "$R/etc/fstab"
# time: no battery-backed clock, and the default chrony sources (NTS) need valid time to start
install -Dm644 $F/plain-ntp.sources "$R/etc/chrony/sources.d/plain-ntp.sources"
# Ubuntu's own NTS sources would stay selected and fail (certificates need valid time), and chrony then
# refuses to use any other source ("no required source"): remove them, the plain-NTP pool above replaces them
rm -f "$R/etc/chrony/sources.d/ubuntu-ntp-pools.sources"
# swap in RAM (zram, zstd)
install -Dm644 $F/zram-generator.conf "$R/etc/systemd/zram-generator.conf"
install -Dm644 $F/99-zram.conf "$R/etc/sysctl.d/99-zram.conf"
install -Dm644 $F/zram.modules-load.conf "$R/etc/modules-load.d/zram.conf"
install -Dm644 $F/i2c-dev.modules-load.conf "$R/etc/modules-load.d/i2c-dev.conf"
install -Dm644 $F/power.conf "$R/etc/jetson-nano/power.conf"      # SUPPLY_W=10 (safe default), documented
# first-boot resize, Ethernet LEDs, GPU watchdog, memory clock
install -d "$R/usr/lib/jetson-nano"
install -m755 $F/firstboot-resize $F/eth-leds $F/jetson-emc-dtb "$R/usr/lib/jetson-nano/"
for u in firstboot-resize eth-leds nvgpu-watchdog jetson-emc-dtb jetson-emc-ok; do install -Dm644 $F/$u.service "$R/usr/lib/systemd/system/$u.service"; done
install -m755 /repo/scripts/on-board/build-llama.sh "$R/usr/local/bin/jetson-build-llama"
install -m755 /repo/scripts/on-board/bench-llama.py "$R/usr/local/bin/jetson-bench-llama"
install -m755 /repo/scripts/on-board/firmware-unzst.sh "$R/usr/local/bin/jetson-firmware-unzst"
install -m755 /repo/scripts/on-board/jetson-gpu.sh "$R/usr/local/bin/jetson-gpu"
install -Dm755 $F/05-jetson-stats "$R/etc/update-motd.d/05-jetson-stats"
install -m755 /repo/scripts/on-board/jetson-fan.sh "$R/usr/local/bin/jetson-fan"
ch systemctl enable ssh systemd-networkd systemd-resolved chrony serial-getty@ttyS0.service \
  firstboot-resize.service eth-leds.service nvgpu-watchdog.service jetson-emc-dtb.service jetson-emc-ok.service
ch locale-gen en_US.UTF-8 >/dev/null 2>&1 || true
ch useradd -m -s /bin/bash -G sudo,video,render,adm ubuntu
echo 'ubuntu:ubuntu' | ch chpasswd; ch chage -d 0 ubuntu     # default login, password change forced at first login

rm -f "$R/usr/sbin/policy-rc.d"
ch apt-get clean; rm -rf "$R"/var/lib/apt/lists/* "$R"/tmp/*
umount -l "$R/dev/pts" "$R/dev" "$R/sys" "$R/proc"; trap - EXIT
tar --numeric-owner -C "$R" -cf - . | zstd -T0 -3 -f > /out/rootfs.tar.zst
ls -la /out/rootfs.tar.zst; du -sh "$R"
