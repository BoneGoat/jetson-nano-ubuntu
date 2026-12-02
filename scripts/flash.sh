#!/bin/bash
# Write the image to an SD card.   usage: sudo scripts/flash.sh /dev/sdX [image.img.xz]
# Refuses anything that is not a whole, unmounted, removable-looking disk and asks you to type the device name.
set -euo pipefail
DEV=${1:-}; IMG=${2:-out/jetson-nano-ubuntu-26.04.img.xz}
[ -n "$DEV" ] || { echo "usage: sudo $0 /dev/sdX [image.img.xz]   (lsblk shows the card)" >&2; exit 2; }
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)" >&2; exit 2; }
[ -b "$DEV" ] || { echo "$DEV is not a block device" >&2; exit 2; }
[ -f "$IMG" ] || { echo "image not found: $IMG" >&2; exit 2; }
[ "$(lsblk -dno TYPE "$DEV")" = disk ] || { echo "$DEV is not a whole disk (give /dev/sdX, not a partition)" >&2; exit 2; }
if lsblk -no MOUNTPOINTS "$DEV" | grep -q .; then echo "$DEV has mounted partitions; unmount them first" >&2; exit 2; fi
# never the disk that holds the running system
ROOT_DISK=$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" 2>/dev/null | head -1 || true)
[ "/dev/$ROOT_DISK" != "$DEV" ] || { echo "$DEV holds the running system" >&2; exit 2; }
SIZE=$(lsblk -dbno SIZE "$DEV"); [ "$SIZE" -ge $((7*1024*1024*1024)) ] || { echo "card is smaller than 7 GB" >&2; exit 2; }
echo "About to ERASE:"; lsblk -o NAME,SIZE,MODEL,TRAN,RM "$DEV"
read -rp "Type the device name ($DEV) to continue: " a; [ "$a" = "$DEV" ] || { echo aborted; exit 1; }
case $IMG in
  *.xz) xz -dc "$IMG" | dd of="$DEV" bs=4M conv=fsync status=progress ;;
  *)    dd if="$IMG" of="$DEV" bs=4M conv=fsync status=progress ;;
esac
sync; partprobe "$DEV" 2>/dev/null || true
echo "Done. Put the card in the Nano and power it on. The first boot grows the filesystem to the card:"
echo "this can take about 10 minutes on a 256 GB card. Do not power off."
