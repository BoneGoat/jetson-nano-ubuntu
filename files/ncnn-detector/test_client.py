#!/usr/bin/env python3
"""Imitates Frigate's zmq detector: handshake, then sends a frame and prints the detections.
usage: test_client.py [endpoint] [image] [count]   (default tcp://127.0.0.1:5555, a generated test picture, 20 requests)"""
import json, sys, time
import numpy as np, zmq
from PIL import Image
ep = sys.argv[1] if len(sys.argv) > 1 else "tcp://127.0.0.1:5555"
img = sys.argv[2] if len(sys.argv) > 2 else None
count = int(sys.argv[3]) if len(sys.argv) > 3 else 20
s = zmq.Context().socket(zmq.REQ); s.setsockopt(zmq.RCVTIMEO, 30000); s.connect(ep)
s.send_multipart([json.dumps({"model_request": True, "model_name": "yolo11n.ncnn"}).encode()])
print("handshake:", json.loads(s.recv_multipart()[0]))
if img: frame = np.asarray(Image.open(img).convert("RGB").resize((320, 320)), dtype=np.uint8)
else: frame = np.random.default_rng(0).integers(0, 255, (320, 320, 3), dtype=np.uint8)
t = []
for i in range(count):
    t0 = time.time()
    s.send_multipart([json.dumps({"shape": [1, 320, 320, 3], "dtype": "uint8", "model_type": "yolo-generic"}).encode(), frame[None].tobytes()])
    r = s.recv_multipart(); t.append((time.time() - t0) * 1000)
det = np.frombuffer(r[0], np.float32).reshape(20, 6)
print("reply bytes:", len(r[0]), " round trip ms: first %.0f, median %.0f" % (t[0], sorted(t)[len(t) // 2]))
for d in det:
    if d[1] > 0: print("class %d score %.2f box ymin %.2f xmin %.2f ymax %.2f xmax %.2f" % tuple(d))
