#!/bin/bash
# Stage 1 (container): cross-build the Tegra210 kernel as an Ubuntu .deb (device trees: stage 15-dtb.sh).
#   in : /src (upstream project, for patches + config)   out: /out/debs
set -euo pipefail
PK=/src/packaging/linux-nano
W=/work/kernel; mkdir -p "$W" /out/debs /out/dtb; cd "$W"
VER=7.2.11

[ -f linux-7.2.tar.xz ]   || curl -fL -o linux-7.2.tar.xz   https://www.kernel.org/pub/linux/kernel/v7.x/linux-7.2.tar.xz
[ -f patch-$VER.xz ]      || curl -fL -o patch-$VER.xz      https://www.kernel.org/pub/linux/kernel/v7.x/patch-$VER.xz
echo "381ae4b20294dcf4b8f63f1fd1bb7017  linux-7.2.tar.xz" | md5sum -c
echo "eea8855ac968044d2669adfe1bf3fce1  patch-$VER.xz"   | md5sum -c

rm -rf linux-7.2; tar xf linux-7.2.tar.xz; cd linux-7.2
xzcat ../patch-$VER.xz | patch -p1 -s
# 0001-0005: Arch Linux ARM's patches; 0101-0103: Tegra210 EMC, tegra-drm modifiers, xhci-tegra reboot fix
for p in 0001 0002 0003 0004 0005 0101 0102 0103; do patch -p1 -s < "$PK"/$p-*.patch; done
# this repository's own patches (patches/*.patch); see the header of each file
for p in /repo/patches/*.patch; do [ -e "$p" ] || continue; patch -p1 -s < "$p"; done
echo "-nano" > localversion.20-pkgname

export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
cp "$PK/config" .config
scripts/kconfig/merge_config.sh -m .config "$PK/config.nano" /repo/files/config.jetson-ubuntu >/dev/null
make olddefconfig
# every line of the project's fragment must survive olddefconfig
while read -r l; do
  [[ $l = CONFIG_* ]] || continue
  grep -qxF "$l" .config || { echo "config.nano: $l not applied" >&2; exit 1; }
done < <(cat "$PK/config.nano" /repo/files/config.jetson-ubuntu)
scripts/config --disable DEBUG_INFO_BTF --disable SYSTEM_TRUSTED_KEYS --disable SYSTEM_REVOCATION_KEYS --set-str LOCALVERSION ""
make olddefconfig

# bindeb-pkg builds linux-image, linux-headers and linux-libc-dev. DPKG_FLAGS=-d skips the cross build-dep check.
# The image package is the one we need; do not fail the stage on the optional headers package.
make -j"$(nproc)" DPKG_FLAGS=-d DTC_FLAGS="-@" bindeb-pkg KDEB_PKGVERSION=$VER-1nano1 LOCALVERSION= > "$W/bindeb.log" 2>&1 || true
ls "$W"/linux-image-*.deb >/dev/null 2>&1 || { tail -40 "$W/bindeb.log"; echo "kernel image package was not built" >&2; exit 1; }
cp "$W"/linux-*.deb /out/debs/

echo "kernel stage done:"; ls -la /out/debs
echo "(device trees: stage dtb)"
