# Frigate on the Nano

**Status (one A02 board, 2026-12-04): Frigate 0.18.3 (Docker, `stable`) ran for a few minutes against three real Reolink
cameras, with detection on the Nano GPU through `ncnn-zmq-detector`. No long run, no recording, no multi-camera test.**

## What Frigate needs and what the Nano has

| Need | Nano |
|---|---|
| Docker (Frigate ships as a container) | not in the image (`apt install docker.io`, Ubuntu's package 29.1.3 works on this kernel, see "Real Frigate test") |
| Video decode | **CPU only** (hardware decode is not usable, [VIDEO-CAMERA.md](VIDEO-CAMERA.md)). Measured with synthetic clips, memory at 1600 MHz: a 720p 5 fps stream costs about 8% of one core, a 1080p 15 fps stream about 36% (with the memory at 204 MHz: about 10% and about half a core). Frigate records the main stream with `-c copy` (no decode) and decodes only the detect stream |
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
* Build and install: `files/ncnn-detector/build.sh` (needs `cmake g++ git libvulkan-dev libzmq3-dev nlohmann-json3-dev`);
  it installs `/usr/local/bin/ncnn-zmq-detector`, the model, and `ncnn-zmq-detector.service` (not enabled by default). **`build.sh` itself has not been run end to end**: the same steps were done by hand on the board and the service was tested from those files.
* `test_client.py` imitates Frigate's side of the protocol (handshake, frames) for testing.

### Measurements (YOLO11n at 320x320, one test photo with a bus and four people)

Memory clock matters a lot here: the first measurements (2026-12-03) were taken with the DRAM at 204 MHz, the second set (2026-12-04) at 1600 MHz,
which is how the board is meant to run ([MEMORY-CLOCK.md](MEMORY-CLOCK.md)).

| Where it runs | Per frame, round trip through ZMQ, memory 1600 MHz | same, memory 204 MHz | Detections |
|---|---|---|---|
| GPU (Vulkan), as a systemd service | median **43 ms** (first request 217 ms) | median 111 ms, server-side mean 108 ms | bus 0.88, people 0.87/0.84/0.84/0.54 (204 MHz run) |
| CPU, server started with `--cpu` | median 131 ms | median 265 ms (2 threads) | same objects, same scores (204 MHz run) |

So about 23 detections per second on the GPU at 320x320 (was about 9), and the CPU cores stay free for decoding. For comparison,
`ncnn`'s `benchncnn` (4 CPU threads against the GPU, ms per frame, memory 1600 MHz): `yolo-fastest-1.1` 25 vs 13, `nanodet_m` 48 vs 29,
`mobilenet_ssd` 90 vs 39, `mobilenetv2_yolov3` 123 vs 49, `yolov4-tiny` 154 vs 72; raw lists with the 204 MHz values in
[results/ncnn-benchncnn.txt](results/ncnn-benchncnn.txt). Smaller or faster models (`yolo-fastest`, `nanodet`) would raise the rate but need
their own decoding code.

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

## Real Frigate test (2026-12-04, memory still at 204 MHz for the numbers in this section and the next two)

* Setup: `docker.io` 29.1.3 from Ubuntu works on the 7.2.11 kernel (overlayfs, cgroup v2, host networking). Image
  `ghcr.io/blakeblackshear/frigate:stable` (0.18.3, about 6 GB). `files/frigate/run-frigate.sh` starts it; the camera account and
  password come from environment variables (`CAM_USER`, `CAM_PASS`) and never from the config; the camera addresses come from
  `CAM_HOST_CAM1`, `CAM_HOST_CAM2`, `CAM_HOST_CAM3` or from `~/.frigate-hosts` on the board.
* Result after ~2 minutes: container healthy, Frigate's zmq plugin completed the model handshake with our server, camera at
  5.0 fps with no reconnects or stalls, detector inference 120 ms (server log mean 114 ms), whole system about 10% CPU, container
  about 720 MB RAM. Frigate warns that no hwaccel was detected, so ffmpeg decodes on the CPU (about 8% of one core for a 640x480 H.264 sub stream).
* Gotcha: **give Frigate the raw password.** Frigate URL-encodes the password in RTSP URLs itself; pre-encoding `!` as `%21`
  gives `%2521` and the camera answers `401 Unauthorized` in a retry loop (which can lock the account).
* This Ubuntu uses `sudo-rs`, which ignores `sudo -E`, so the script runs as a normal user and calls `sudo docker`.
* Without a monitor this was checked through Frigate's API and logs only; the web UI was not looked at.

### Three cameras (2026-12-04, first 2 minutes, memory at 204 MHz)

* Three cameras (all Reolink, sub streams, 5 fps each, CPU decode): all three connected, "excellent" quality, no reconnects.
* The detector is the bottleneck: inference about 150 ms with three cameras, about 6.6 detections per second in total (2.2 per camera),
  and Frigate skips many detection frames (2.8-4.6 per second per camera) while the scene is busy right after start. Container CPU about 140%, RAM about 1 GB, board temperature 41-43 C.
* Before the third camera worked, the cam2 camera answered 401 (wrong password); disabling it at runtime with
  `PUT /api/config/set` (body `{"config_data":{"cameras":{"cam2":{"enabled":false}}},"requires_restart":0}`) stopped the retry loop.

### Bigger model: yolo11s (2026-12-04, timing only, memory at 204 MHz; 1600 MHz values in the next section)

[results/ncnn-yolo11-bench.txt](results/ncnn-yolo11-bench.txt): at 320x320 `yolo11s` takes about 202 ms per frame on the GPU against 96 ms for `yolo11n`
(2.1x; CPU 513 ms against 217 ms). Memory is not the limit (about 1.7 GB of 3.9 GB used with three cameras); GPU time is.
The server's decoder was written for the pre-exported nihui `yolo11n` heads; Ultralytics' own export, used here for timing, has a different output layout, so `yolo11s` is not usable with the server without more work.

### Missing clip for an alert (2026-12-04)

The alert at 10:02:26-10:02:33 (person at camera 1) had no video; the 09:32 alert did. With `retain.mode: active_objects` no recording segment
was kept for the 10:02 alert (the database held no recordings rows after 09:32). Nothing was logged. The most likely cause is that mode
(it only keeps segments with an active, i.e. moving, tracked object); the config now uses `mode: motion`. Not yet confirmed on a new alert.

### Memory clock changed everything (2026-12-04)

The numbers in the "Real Frigate test", "Three cameras" and "Bigger model" sections were taken with the DRAM at 204 MHz (the 1600 MHz setup had been disabled after an earlier failed boot,
see [MEMORY-CLOCK.md](MEMORY-CLOCK.md)). After re-enabling it: `yolo11n` on the GPU 37.8 ms per frame (was 95.5), `yolo11s` 88.9 ms (was 201.7); in Frigate with three
cameras at 5 fps the detector reports 52 ms (was 150-195 ms), no skipped detection frames (was 2.8-4.6 per second per camera), container CPU about 90% (was about 200%).
Check `cat /sys/kernel/debug/clk/emc/clk_rate` reads 1600000000 before trusting any speed number from this board.

## Not done / unknown

* Main (full resolution) stream, recording, audio detection, multi-camera load, sustained run (temperature, memory), moving objects (the test scene had one parked car).
* At 1600 MHz one detector handles about 20 inferences per second (43-52 ms each); Frigate only sends regions that moved. A real busy scene on three cameras has not been tested.
* Hardware video decode is not available (see [VIDEO-CAMERA.md](VIDEO-CAMERA.md)), so every stream is decoded on the CPU.
