# Speech recognition: Parakeet-TDT-0.6B-v3 on the Nano, and HLS streams

NVIDIA's [parakeet-tdt-0.6b-v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (600 M parameters, 25 European
languages, CC-BY-4.0) runs on the Nano's GPU through NVIDIA's own C++/ggml runtime
[NeMo-Speech.cpp](https://github.com/NVIDIA/NeMo-Speech.cpp) (Apache-2.0). The model repository already contains a
Q8_0 GGUF (681 MiB). The runtime's prebuilt CUDA packages cover newer Jetsons (Orin and later); for the Nano's `sm_53` GPU it
is built from source, which `./build.sh asr` does on the PC the same way as the llama.cpp build.

## Result (2026-12-03, A02, kernel 7.2.11, EMC 1600 MHz, GPU governor automatic)

| Backend | Real-time factor | |
|---|---|---|
| CPU (4x A57) | 0.89x | slower than real time: a live stream cannot be followed |
| **GPU (Tegra X1, `sm_53`)** | **3.2x** | the first request takes about 7 s longer (CUDA warm-up) |

132 s of audio (an 11 s and a 33 s clip, three repetitions each), offline mode, `nemo-speech bench asr`; the transcript of the
11 s clip (the JFK speech from the project's test files) is word for word right on both backends.
Raw output: [docs/results/nemo-speech-parakeet.txt](results/nemo-speech-parakeet.txt).

**HLS stream, end to end.** `scripts/on-board/hls-asr.py` lets ffmpeg read an HLS URL and cut the audio into 20 s chunks, sends each
chunk to a `nemo-speech serve` that keeps the model loaded, and prints the text. Against a live HLS source (a local ffmpeg
stream paced in real time) every 20 s chunk took 5.1 s to transcribe (3.8x real time), so it keeps up; the delay from speech
to text is about the chunk length plus that, roughly 25 s with 20 s chunks.

**Not tested / limits.**

* The test source was one repeated English clip. Other languages, noisy audio, music and a real station were **not** tested, so
  accuracy on real streams is unknown.
* Parakeet TDT is an offline model: NeMo-Speech.cpp's CLI rejects `--stream` for it. Chunking cuts words that straddle a
  boundary (visible in the test output: "...ask not what your country can do for / you, ask what..."); cutting at pauses
  (a voice-activity detector) or overlapping the chunks would help, and is not done here. The runtime's streaming models
  (Nemotron Speech Streaming) are separate models, not tested.
* The model needs about 0.7 GB of RAM next to the OS; it fits beside a small LLM, not beside the 2.5 GiB ones
  ([docs/BENCHMARKS.md](BENCHMARKS.md)).

## Use

On the PC (needs the `rootfs`, `cuda` and `llama` stages first, since it uses the llama stage's private CUDA toolkit):

```
./build.sh asr                                   # out/nemo-speech-sm53-aarch64.tar.zst, a few minutes
scp out/nemo-speech-sm53-aarch64.tar.zst ubuntu@<ip>:
```

`NEMO_SPEECH_COMMIT=<sha> ./build.sh asr` builds another commit (the default is the one measured here, 0.3.1).

On the Nano:

```
zstd -dc nemo-speech-sm53-aarch64.tar.zst | tar -xf -
sudo apt install ffmpeg curl
curl -L -O https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/resolve/main/parakeet-tdt-0.6b-v3.q8_0.gguf
cd nemo-speech && export LD_LIBRARY_PATH=$PWD
./nemo-speech transcribe audio.wav --model ../parakeet-tdt-0.6b-v3.q8_0.gguf          # one file
./nemo-speech serve --asr-model ../parakeet-tdt-0.6b-v3.q8_0.gguf --device cuda --no-ui &   # http://127.0.0.1:8080
python3 hls-asr.py https://example.com/stream.m3u8 20                                 # HLS: 20 s chunks
```

(`hls-asr.py` is `scripts/on-board/hls-asr.py`; copy it over.) The server listens on 127.0.0.1 only unless `--host` says
otherwise, and has no authentication unless `--api-key` is set.

## How it is built

`scripts/70-nemo-speech.sh` clones NeMo-Speech.cpp at the pinned commit (its `llama.cpp` submodule provides ggml; the project
applies its own ggml patches itself), builds SentencePiece as a static aarch64 archive, and configures the `cuda-server` preset
with the settings of the llama.cpp build: x86 `nvcc` for `sm_53` (`CMAKE_CUDA_ARCHITECTURES=53`), aarch64 `g++` 13,
`-mcpu=cortex-a57`, `GGML_CUDA_NO_VMM=ON`, `GGML_CUDA_FA=OFF`, and `GGML_CPU_ARM_ARCH=armv8-a`. No source changes were needed.
