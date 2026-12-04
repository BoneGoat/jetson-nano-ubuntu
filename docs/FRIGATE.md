# Frigate on the Nano

**Status (one A02 board, 2026-12-04): Frigate 0.18.3 (Docker, `stable`) ran for a few minutes against three real Reolink
cameras, with detection on the Nano GPU through `ncnn-zmq-detector`. No long run; recording is configured (events only) but no recorded clip has been checked yet.**

## What Frigate needs and what the Nano has

| Need | Nano |
|---|---|
| Docker (Frigate ships as a container) | not in the image (`apt install docker.io`, Ubuntu's package 29.1.3 works on this kernel, see "Real Frigate test") |
| Video decode | **CPU only** (hardware decode is not usable, [VIDEO-CAMERA.md](VIDEO-CAMERA.md)). Measured with synthetic clips: a 720p 5 fps stream costs about 8% of one core, a 1080p 15 fps stream about 36%. Frigate records the main stream with `-c copy` (no decode) and decodes only the detect stream |
| Object detection | Frigate's own TensorRT detector needs JetPack 5/6, the community JetPack 4 builds need JetPack 4 userspace; neither fits this image. Options: CPU detector, a Coral USB accelerator (not tried), or **this repository's GPU detector server below** |

## GPU detector server (`files/ncnn-detector/`)

`ncnn-zmq-detector` runs YOLO11n (COCO, 80 classes) with [ncnn](https://github.com/Tencent/ncnn) on the Nano's GPU through
Vulkan and speaks the protocol of Frigate's `zmq` detector (`frigate/detectors/plugins/zmq_ipc.py`, read from Frigate's `dev`
branch; stable release v0.18.3 was current). Frigate sends raw uint8 RGB frames, the server answers with a float32 `[20][6]`
array `{class, score, ymin, xmin, ymax, xmax}` (0..1).

* **ncnn needs a one-line patch** (`ncnn-unified-queue.patch`, applied by `build.sh`): nvgpu's Vulkan driver fails
  `vkCreateDevice` with `VK_ERROR_DEVICE_LOST` as soon as a queue is requested in the GPU's second, transfer-only queue
  family. Bisected with `vkCreateDevice` calls: compute queues (up to 16), extensions and feature chains all work; only that
  family fails, with nothing in `dmesg`. The patch makes ncnn use the compute family for transfers (ncnn's single-family mode).
  Other Vulkan programs that ask for a dedicated transfer queue will probably fail the same way.
* **Optional, not in the image.** Easiest: cross-build on the PC with `./build.sh detector` (no rootfs needed; output
  `out/ncnn-detector-aarch64.tar.zst`, about 10 MB, ZeroMQ linked statically), copy it to the board and run
  `tar --zstd -xf ncnn-detector-aarch64.tar.zst && sudo ./ncnn-detector/install.sh` (installs and enables the service; needs only `libgomp1`).
  A binary built this way was run on the board: GPU, correct detections on the test picture.
  The service waits up to 60 s for `/dev/nvmap` and `/dev/nvhost-gpu`; without them ncnn silently falls back to the CPU (3x slower).
* Alternative, build on the board: `files/ncnn-detector/build.sh` (needs `cmake g++ git libvulkan-dev libzmq3-dev nlohmann-json3-dev`);
  it installs `/usr/local/bin/ncnn-zmq-detector`, the model, and `ncnn-zmq-detector.service` (not enabled by default). **`build.sh` itself has not been run end to end**: the same steps were done by hand on the board and the service was tested from those files.
* `test_client.py` imitates Frigate's side of the protocol (handshake, frames) for testing.

### Measurements (YOLO11n at 320x320, one test photo with a bus and four people)

The board must run its memory at 1600 MHz for these numbers (`cat /sys/kernel/debug/clk/emc/clk_rate` reads `1600000000`; see [MEMORY-CLOCK.md](MEMORY-CLOCK.md)).

| Where it runs | Per frame, round trip through ZMQ |
|---|---|
| GPU (Vulkan), as a systemd service | median **43 ms** (the first request takes about 217 ms) |
| CPU, server started with `--cpu` | median 131 ms |

Same objects and scores on both (bus 0.88, people 0.87/0.84/0.84/0.54). So about 23 detections per second on the GPU at 320x320, and the CPU cores stay free for decoding. For comparison,
`ncnn`'s `benchncnn` (4 CPU threads against the GPU, ms per frame): `yolo-fastest-1.1` 25 vs 13, `nanodet_m` 48 vs 29,
`mobilenet_ssd` 90 vs 39, `mobilenetv2_yolov3` 123 vs 49, `yolov4-tiny` 154 vs 72; raw list in
[results/ncnn-benchncnn.txt](results/ncnn-benchncnn.txt). Smaller or faster models (`yolo-fastest`, `nanodet`) would raise the rate but need
their own decoding code. A bigger model, `yolo11s`, takes 89 ms on the GPU against 38 ms for `yolo11n` in `benchncnn`
([results/ncnn-yolo11-bench.txt](results/ncnn-yolo11-bench.txt)); it is not usable with the server as it is, because the server's decoder was written for the pre-exported nihui `yolo11n` heads and Ultralytics' own export (used for the timing) has a different output layout.

### Frigate configuration (ran for a short test; files in `files/frigate/`)

    detectors:
      ncnn:
        type: zmq
        endpoint: tcp://127.0.0.1:5555     # the service listens on loopback; use tcp://*:5555 in the unit for a remote Frigate
    model:
      path: /config/yolo11n.ncnn            # only used as a name; the server loads its own model
      width: 320
      height: 320
      input_tensor: nhwc
      input_dtype: int
      model_type: yolo-generic
      labelmap_path: /labelmap/coco-80.txt  # class ids are COCO-80 indexes
    # Frigate in Docker needs host networking (or a mapped port) to reach 127.0.0.1:5555.

## Real Frigate test (2026-12-04)

* Setup: `docker.io` 29.1.3 from Ubuntu works on the 7.2.11 kernel (overlayfs, cgroup v2, host networking). Image
  `ghcr.io/blakeblackshear/frigate:stable` (0.18.3, about 6 GB). `files/frigate/run-frigate.sh` starts it; the camera account and
  password come from environment variables (`CAM_USER`, `CAM_PASS`) and never from the config; the camera addresses come from
  `CAM_HOST_CAM1`, `CAM_HOST_CAM2`, `CAM_HOST_CAM3` or from `~/.frigate-hosts` on the board.
* Three Reolink cameras, sub streams at 5 fps each (CPU decode): all three connected with "excellent" quality and no reconnects. Frigate's zmq plugin completed the model handshake with our server.
  The detector reports about 52 ms per inference, no detection frames are skipped, the Frigate container uses about 90% CPU (of four cores) and about 1.1 GB RAM, load average about 2.6, board temperatures 55-57 C.
  Frigate warns that no hwaccel was detected, so ffmpeg decodes on the CPU.
* Gotcha: **give Frigate the raw password.** Frigate URL-encodes the password in RTSP URLs itself; pre-encoding `!` as `%21`
  gives `%2521` and the camera answers `401 Unauthorized` in a retry loop (which can lock the account). A camera that answers 401 can be
  switched off at runtime with `PUT /api/config/set` (body `{"config_data":{"cameras":{"cam2":{"enabled":false}}},"requires_restart":0}`) to stop the retries.
* This Ubuntu uses `sudo-rs`, which ignores `sudo -E`, so the script runs as a normal user and calls `sudo docker`.
* Without a monitor this was checked through Frigate's API and logs only; the web UI was not looked at.
* The Nano's clock starts at an old date until NTP syncs, so Docker shows Frigate as "Up 2 months" and events right after boot can carry wrong times.

### Missing clip for an alert (2026-12-04)

The alert at 10:02:26-10:02:33 (person at camera 1) had no video; the 09:32 alert did. With `retain.mode: active_objects` no recording segment
was kept for the 10:02 alert (the database held no recordings rows after 09:32). Nothing was logged. The most likely cause is that mode
(it only keeps segments with an active, i.e. moving, tracked object); the config now uses `mode: motion`. Not yet confirmed on a new alert.

## Not done / unknown

* Recorded clips (see the missing-clip note), audio detection, sustained run (temperature, memory), busy scenes with moving objects (the test scenes had little movement).
* One detector handles about 20 inferences per second (43-52 ms each); Frigate only sends regions that moved. A real busy scene on three cameras has not been tested.
* Hardware video decode is not available (see [VIDEO-CAMERA.md](VIDEO-CAMERA.md)), so every stream is decoded on the CPU.
