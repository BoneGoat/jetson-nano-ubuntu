#!/bin/bash
# On the Nano: install the prebuilt detector (from ./build.sh detector on the PC) and start it.
#   tar --zstd -xf ncnn-detector-aarch64.tar.zst && sudo ./ncnn-detector/install.sh
# Needs only libgomp1 (OpenMP), which the image already has. Frigate then uses tcp://127.0.0.1:5555 (docs/FRIGATE.md).
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }
H=$(cd "$(dirname "$0")" && pwd)
install -m755 "$H/ncnn-zmq-detector" /usr/local/bin/
install -d /usr/local/share/ncnn-detector
install -m644 "$H/yolo11n.ncnn.param" "$H/yolo11n.ncnn.bin" /usr/local/share/ncnn-detector/
install -m644 "$H/ncnn-zmq-detector.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now ncnn-zmq-detector
echo "installed: $(cat "$H/VERSION")"
