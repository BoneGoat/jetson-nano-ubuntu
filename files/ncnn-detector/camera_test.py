#!/usr/bin/env python3
"""Pull a Reolink RTSP stream with ffmpeg and run the frames through the ncnn zmq detector.

Credentials come from the environment only (never from argv, never printed):
  CAM_USER  camera account (default admin)
  CAM_PASS  its password (required)
  CAM_HOST  camera address (default 192.0.2.1)
usage: CAM_PASS=... camera_test.py [--stream sub|main] [--seconds 30] [--fps 2] [--endpoint tcp://127.0.0.1:5555]
"""
import argparse, json, os, subprocess, sys, time
from urllib.parse import quote
import numpy as np, zmq

ap = argparse.ArgumentParser()
ap.add_argument("--stream", choices=["sub", "main"], default="sub")
ap.add_argument("--seconds", type=int, default=30)
ap.add_argument("--fps", type=float, default=2)
ap.add_argument("--endpoint", default="tcp://127.0.0.1:5555")
ap.add_argument("--size", type=int, default=320)
a = ap.parse_args()

user, pw, host = os.environ.get("CAM_USER", "admin"), os.environ.get("CAM_PASS"), os.environ.get("CAM_HOST", "192.0.2.1")
if not pw:
    sys.exit("set CAM_PASS (and optionally CAM_USER, CAM_HOST) in the environment")
url = f"rtsp://{quote(user, safe='')}:{quote(pw, safe='')}@{host}:554/h264Preview_01_{a.stream}"
labels = "person bicycle car motorcycle airplane bus train truck boat traffic-light fire-hydrant stop-sign parking-meter bench bird cat dog horse sheep cow elephant bear zebra giraffe backpack umbrella handbag tie suitcase frisbee skis snowboard sports-ball kite baseball-bat baseball-glove skateboard surfboard tennis-racket bottle wine-glass cup fork knife spoon bowl banana apple sandwich orange broccoli carrot hot-dog pizza donut cake chair couch potted-plant bed dining-table toilet tv laptop mouse remote keyboard cell-phone microwave oven toaster sink refrigerator book clock vase scissors teddy-bear hair-drier toothbrush".split()

s = zmq.Context().socket(zmq.REQ); s.setsockopt(zmq.RCVTIMEO, 30000); s.connect(a.endpoint)
s.send_multipart([json.dumps({"model_request": True, "model_name": "yolo11n.ncnn"}).encode()])
print("detector handshake:", json.loads(s.recv_multipart()[0]))

# Stream info (codec/size/fps) without printing the URL.
p = subprocess.run(["ffprobe", "-v", "error", "-rtsp_transport", "tcp", "-select_streams", "v:0",
                    "-show_entries", "stream=codec_name,width,height,avg_frame_rate", "-of", "csv=p=0", url],
                   capture_output=True, text=True, timeout=30)
if p.returncode:
    print("ffprobe failed:", p.stderr.replace(pw, "***").replace(quote(pw, safe=""), "***").strip()[-300:]); sys.exit(1)
print("stream:", p.stdout.strip())

n = a.size
ff = subprocess.Popen(["ffmpeg", "-v", "error", "-rtsp_transport", "tcp", "-i", url, "-vf", f"fps={a.fps},scale={n}:{n}",
                       "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE)
t_end, frames, lat, seen = time.time() + a.seconds, 0, [], {}
try:
    while time.time() < t_end:
        buf = ff.stdout.read(n * n * 3)
        if len(buf) < n * n * 3: print("stream ended"); break
        t0 = time.time()
        s.send_multipart([json.dumps({"shape": [1, n, n, 3], "dtype": "uint8", "model_type": "yolo-generic"}).encode(), buf])
        det = np.frombuffer(s.recv_multipart()[0], np.float32).reshape(20, 6)
        lat.append((time.time() - t0) * 1000); frames += 1
        for d in det:
            if d[1] > 0:
                c = int(d[0]); name = labels[c] if c < len(labels) else str(c)
                seen[name] = max(seen.get(name, 0), float(d[1]))
                print(f"frame {frames}: {name} {d[1]:.2f} box y {d[2]:.2f}-{d[4]:.2f} x {d[3]:.2f}-{d[5]:.2f}")
finally:
    ff.kill()
if frames:
    print(f"{frames} frames, detector round trip median {sorted(lat)[len(lat)//2]:.0f} ms; best score per class: {seen or 'nothing detected'}")
