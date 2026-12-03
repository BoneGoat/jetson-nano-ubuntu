#!/bin/bash
# Build ncnn (Vulkan, with the unified-queue patch) and the Frigate ZMQ detector on the Nano, install under /usr/local.
# Needs: sudo apt install cmake g++ git libvulkan-dev libzmq3-dev nlohmann-json3-dev curl
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); W=${WORK:-$HOME/ncnn-detector-build}; mkdir -p "$W" && cd "$W"
[ -d ncnn ] || { git clone -q --depth 1 https://github.com/Tencent/ncnn.git; git -C ncnn submodule update -q --init --depth 1; }
git -C ncnn apply --check "$HERE/ncnn-unified-queue.patch" 2>/dev/null && git -C ncnn apply "$HERE/ncnn-unified-queue.patch"
cmake -S ncnn -B ncnn/build -DCMAKE_BUILD_TYPE=Release -DNCNN_VULKAN=ON -DNCNN_BUILD_BENCHMARK=OFF -DNCNN_BUILD_EXAMPLES=OFF \
      -DNCNN_BUILD_TOOLS=OFF -DNCNN_PYTHON=OFF -DNCNN_BUILD_TESTS=OFF
make -C ncnn/build -j"$(nproc)"
cmake --install ncnn/build --prefix "$W/ncnn-install"
cmake -S "$HERE" -B build -DCMAKE_BUILD_TYPE=Release -Dncnn_DIR="$W/ncnn-install/lib/cmake/ncnn"
make -C build
sudo install -m755 build/ncnn-zmq-detector /usr/local/bin/
sudo install -d /usr/local/share/ncnn-detector
for f in yolo11n.ncnn.param yolo11n.ncnn.bin; do
  [ -f "$W/$f" ] || curl -fsSL -o "$W/$f" "https://raw.githubusercontent.com/nihui/ncnn-assets/master/models/$f"
  sudo install -m644 "$W/$f" /usr/local/share/ncnn-detector/
done
sudo install -m644 "$HERE/ncnn-zmq-detector.service" /etc/systemd/system/
echo "installed; start with: sudo systemctl enable --now ncnn-zmq-detector"
