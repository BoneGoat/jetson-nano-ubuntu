#!/bin/bash
# Stage (container, optional): cross-build the Frigate object-detection server (ncnn on Vulkan + ZeroMQ) for the Nano on the x86 PC.
# Not part of the image. Builds a tarball that files/ncnn-detector/install.sh unpacks on a running board; see docs/FRIGATE.md.
#   out: /out/ncnn-detector-aarch64.tar.zst
set -euo pipefail
git config --global --add safe.directory "*"
W=/work/detector; D=/repo/files/ncnn-detector; mkdir -p "$W" /out
NCNN_COMMIT=${NCNN_COMMIT:-c8a41dfa3b769ad42ddf3fd391acfb64ecdf4e1a}   # what the numbers in docs/FRIGATE.md were measured with
ZMQ_TAG=v4.3.5
JSON_TAG=v3.11.3
CC=aarch64-linux-gnu-gcc-13; CXX=aarch64-linux-gnu-g++-13
TC="-DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_C_COMPILER=$CC -DCMAKE_CXX_COMPILER=$CXX -DCMAKE_C_FLAGS=-mcpu=cortex-a57 -DCMAKE_CXX_FLAGS=-mcpu=cortex-a57"

# ncnn (Vulkan through its own loader: no libvulkan needed to build) with the unified-queue patch
if [ ! -d "$W/ncnn/.git" ]; then git clone -q https://github.com/Tencent/ncnn.git "$W/ncnn"; fi
git -C "$W/ncnn" fetch -q origin "$NCNN_COMMIT" 2>/dev/null || true
git -C "$W/ncnn" checkout -q -f "$NCNN_COMMIT"; git -C "$W/ncnn" submodule update -q --init --depth 1
git -C "$W/ncnn" apply "$D/ncnn-unified-queue.patch"
rm -rf "$W/ncnn-build"
cmake -S "$W/ncnn" -B "$W/ncnn-build" -G Ninja -DCMAKE_BUILD_TYPE=Release $TC -DNCNN_VULKAN=ON -DNCNN_BUILD_BENCHMARK=OFF \
  -DNCNN_BUILD_EXAMPLES=OFF -DNCNN_BUILD_TOOLS=OFF -DNCNN_PYTHON=OFF -DNCNN_BUILD_TESTS=OFF
cmake --build "$W/ncnn-build" -j"$(nproc)"
rm -rf "$W/ncnn-install"; cmake --install "$W/ncnn-build" --prefix "$W/ncnn-install"

# ZeroMQ, static (so the board needs no libzmq and its dependency chain)
[ -d "$W/libzmq/.git" ] || git clone -q --depth 1 -b $ZMQ_TAG https://github.com/zeromq/libzmq.git "$W/libzmq"
rm -rf "$W/zmq-build"
cmake -S "$W/libzmq" -B "$W/zmq-build" -G Ninja -DCMAKE_BUILD_TYPE=Release $TC -DBUILD_SHARED=OFF -DBUILD_STATIC=ON -DBUILD_TESTS=OFF \
  -DWITH_DOCS=OFF -DWITH_LIBSODIUM=OFF -DWITH_LIBBSD=OFF -DENABLE_CURVE=OFF -DWITH_PERF_TOOL=OFF -DZMQ_BUILD_TESTS=OFF
cmake --build "$W/zmq-build" -j"$(nproc)"; rm -rf "$W/zmq-install"; cmake --install "$W/zmq-build" --prefix "$W/zmq-install"

# nlohmann/json (header only)
[ -d "$W/json/.git" ] || git clone -q --depth 1 -b $JSON_TAG https://github.com/nlohmann/json.git "$W/json"
rm -rf "$W/json-install"; cmake -S "$W/json" -B "$W/json-build" -G Ninja -DJSON_BuildTests=OFF && cmake --install "$W/json-build" --prefix "$W/json-install"

# the detector itself
rm -rf "$W/det-build"
cmake -S "$D" -B "$W/det-build" -G Ninja -DCMAKE_BUILD_TYPE=Release $TC -Dncnn_DIR="$W/ncnn-install/lib/cmake/ncnn" \
  -Dnlohmann_json_DIR="$(dirname "$(find "$W/json-install" -name nlohmann_jsonConfig.cmake)")" \
  -DZMQ_INCLUDE_DIRS="$W/zmq-install/include" -DZMQ_LIBRARIES="$W/zmq-install/lib/libzmq.a;pthread"
cmake --build "$W/det-build"
file "$W/det-build/ncnn-zmq-detector" | cut -c1-140

# models: the nihui yolo11n export the server's decoder expects
for f in yolo11n.ncnn.param yolo11n.ncnn.bin; do
  [ -f "$W/$f" ] || curl -fsSL -o "$W/$f" "https://raw.githubusercontent.com/nihui/ncnn-assets/master/models/$f"
done

P=$W/pkg/ncnn-detector; rm -rf "$W/pkg"; mkdir -p "$P"
cp "$W/det-build/ncnn-zmq-detector" "$W"/yolo11n.ncnn.param "$W"/yolo11n.ncnn.bin "$D/ncnn-zmq-detector.service" "$D/install.sh" "$P/"
echo "ncnn $NCNN_COMMIT, ZeroMQ $ZMQ_TAG (static), cross-built on $(date -u +%F)" > "$P/VERSION"
tar -C "$W/pkg" -cf - ncnn-detector | zstd -T0 -3 -f > /out/ncnn-detector-aarch64.tar.zst
echo "detector stage done:"; ls -la /out/ncnn-detector-aarch64.tar.zst
