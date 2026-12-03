#!/usr/bin/env python3
"""Transcribe an HLS (or any ffmpeg-readable) audio stream with a local nemo-speech server.

  hls-asr.py URL [chunk_seconds=20] [max_seconds=0]

ffmpeg reads the stream and cuts its audio into chunk_seconds long 16 kHz mono WAV files; every finished chunk is sent to
the server's /v1/audio/transcriptions (default http://127.0.0.1:8080, override with ASR_URL) and the text is printed with
the time it took. Parakeet TDT is an offline model, so this is chunked, not word-by-word streaming: the delay from speech
to text is about chunk_seconds plus the transcription time, and a word that straddles two chunks is cut.
Start the server first, e.g.:  nemo-speech serve --asr-model parakeet-tdt-0.6b-v3.q8_0.gguf --device cuda --no-ui
Needs ffmpeg, ffprobe and curl.
"""
import glob, json, os, shutil, subprocess, sys, tempfile, time

url = sys.argv[1]
chunk = int(sys.argv[2]) if len(sys.argv) > 2 else 20
max_s = int(sys.argv[3]) if len(sys.argv) > 3 else 0
base = os.environ.get("ASR_URL", "http://127.0.0.1:8080")


def curl_json(*args):
    r = subprocess.run(["curl", "-s", *args], capture_output=True, text=True)
    try:
        return json.loads(r.stdout)
    except ValueError:
        return {"error": {"message": r.stdout.strip() or "no answer from " + base}}


models = curl_json(base + "/v1/models").get("data") or []
if not models:
    sys.exit("no ASR model served at %s (start nemo-speech serve first)" % base)
model = models[0]["id"]

d = tempfile.mkdtemp(prefix="hls-asr-")
cmd = ["ffmpeg", "-v", "error", "-i", url, "-vn", "-ac", "1", "-ar", "16000"]
if max_s:
    cmd += ["-t", str(max_s)]
cmd += ["-f", "segment", "-segment_time", str(chunk), "-reset_timestamps", "1", os.path.join(d, "c%04d.wav")]
ff = subprocess.Popen(cmd)

t0 = time.time()
done = 0
audio_s = proc_s = 0.0
try:
    while True:
        files = sorted(glob.glob(os.path.join(d, "c*.wav")))
        running = ff.poll() is None
        ready = files[:-1] if running else files      # the newest file is still being written while ffmpeg runs
        if len(ready) > done:
            path = ready[done]
            done += 1
            dur = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                                       capture_output=True, text=True).stdout or 0)
            t = time.time()
            ans = curl_json("-F", "file=@" + path, "-F", "model=" + model, base + "/v1/audio/transcriptions")
            took = time.time() - t
            text = ans.get("text") or "[error] " + ans.get("error", {}).get("message", "?")
            audio_s += dur
            proc_s += took
            print("[%5.1fs] chunk %d (%.1fs audio, %.1fs to transcribe): %s" % (time.time() - t0, done, dur, took, text), flush=True)
            continue
        if not running and len(ready) <= done:
            break
        time.sleep(0.5)
finally:
    ff.terminate()
    shutil.rmtree(d, ignore_errors=True)
print("done: %d chunks, %.1fs audio, %.1fs processing (%.2fx real time), wall %.1fs"
      % (done, audio_s, proc_s, audio_s / max(proc_s, 1e-9), time.time() - t0))
