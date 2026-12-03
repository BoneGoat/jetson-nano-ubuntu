# Frigate on the Nano

**Status (one A02 board, 2026-12-03): the pieces were measured and a GPU detector server was built and tested against
a stand-in for Frigate's detector client. Frigate itself has not been run.**

## What Frigate needs and what the Nano has

| Need | Nano |
|---|---|
| Docker (Frigate ships as a container) | not in the image (`apt install docker.io`); not tried |
| Video decode | **CPU only** (hardware decode is not usable, [VIDEO-CAMERA.md](VIDEO-CAMERA.md)). Measured with synthetic clips: a 720p 5 fps stream costs about 10% of one core, a 1080p 15 fps stream about half a core. Frigate records the main stream with `-c copy` (no decode) and decodes only the detect stream |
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

| Where it runs | Per frame, round trip through ZMQ | Detections |
|---|---|---|
| GPU (Vulkan), as a systemd service | median **111 ms**, server-side mean 108 ms | bus 0.88, people 0.87/0.84/0.84/0.54 |
| CPU, 2 threads | median 265 ms | same objects, same scores |

So about 9 detections per second on the GPU at 320x320, and the CPU cores stay free for decoding. For comparison,
`ncnn`'s `benchncnn` (4 CPU threads against the GPU, ms per frame): `yolo-fastest-1.1` 84 vs 40, `nanodet_m` 144 vs 78,
`mobilenet_ssd` 238 vs 96, `mobilenetv2_yolov3` 347 vs 123, `yolov4-tiny` 479 vs 182; raw lists in
[results/ncnn-benchncnn.txt](results/ncnn-benchncnn.txt). Smaller or faster models (`yolo-fastest`, `nanodet`) would raise the rate but need
their own decoding code.

### Frigate configuration (**untested**)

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

## Not done / unknown

* Frigate has not been run: the config above and Frigate's behaviour with this server (timeouts, model checks, `model_type`)
  are unverified. The server was only exercised with `test_client.py`.
* No real camera, no RTSP stream, no decode+detect load test, no multi-camera load, no sustained run (temperature, memory).
* 111 ms per frame limits detection to a few cameras with motion; Frigate only sends regions that moved.
* The server uses a fixed score threshold (0.3 by default, `--threshold`); Frigate applies its own minimum scores on top.
