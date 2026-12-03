#!/bin/bash
# Make Ubuntu's compressed firmware usable by this kernel. Installed in the image as jetson-firmware-unzst.
# Ubuntu ships firmware as .zst files (often as symlinks to another .zst); the kernel here only decompresses .xz
# (CONFIG_FW_LOADER_COMPRESS_ZSTD is off), so a driver asking for "intel/ibt-18-16-1.sfi" gets error -2 (not found).
#   usage: sudo jetson-firmware-unzst intel/ibt-18-16-1.sfi 'iwlwifi-9260-*'   (names without .zst; globs allowed)
#          sudo jetson-firmware-unzst --all <directory-under-/lib/firmware>
set -euo pipefail
cd /lib/firmware
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ $# -gt 0 ] || { sed -n '2,8p' "$0" | sed 's/^# \?//'; exit 1; }
list=()
if [ "$1" = --all ]; then
  while IFS= read -r f; do list+=("${f%.zst}"); done < <(find "${2:?directory}" \( -type f -o -type l \) -name '*.zst')
else
  for p in "$@"; do for f in $p.zst; do [ -e "$f" ] && list+=("${f%.zst}"); done; done
fi
n=0
for f in "${list[@]}"; do
  [ -e "$f" ] && continue                                   # already there
  zstd -dcq "$(readlink -f "$f.zst")" > "$f.tmp" && mv "$f.tmp" "$f" && n=$((n+1)) || rm -f "$f.tmp"
done
echo "decompressed $n firmware file(s); reload the driver (for Bluetooth: modprobe -r btusb && modprobe btusb)"
