# LLM inference benchmarks (llama.cpp, CUDA, Jetson Nano 4 GB)

Measured on a Jetson Nano Developer Kit A02 running this image (kernel 7.2.11, nvgpu R36 port,
CUDA 12.9.2, nanoblas), booted from a USB SSD, memory clock 1600 MHz, 5 V 4 A barrel-jack supply, CPU governor
`performance` at 1479 MHz, 4-pin PWM fan under automatic control. The first set of numbers is from 2026-12-01
(GPU held at 537 to 614 MHz by the 10 W profile), the clock comparison below from 2026-12-03.

llama.cpp `c82b798`, built for `sm_53` (`-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=53`). **It is now cross-built on
a PC** (`./build.sh llama`, about 2 minutes on 14 cores; the same compile took about 3 hours on the Nano itself,
`jetson-build-llama`). The cross-built binary reproduces the on-Nano numbers: the 614 MHz rows below match the
2026-12-01 results of the Nano-built binary within about 2%. The GGUF files were downloaded again for this run (Qwen's
and bartowski's published quantisations) and differ from the earlier ones by a few MiB.

## Results: GPU clock 614 MHz against 921.6 MHz (`jetson-bench-llama`, `llama-bench -ngl 99 -p 128 -n 32 -r 3`, tokens/s)

With a 4 A supply set `SUPPLY_W=20` in `/etc/jetson-nano/power.conf` (the default `SUPPLY_W=10` caps the GPU at
614 MHz); the clock was pinned for each run by setting the devfreq `min_freq`. Order of the runs: 614, 921.6,
automatic, 614 again.

| Model (GGUF) | Size | pp128 @614 | pp128 @921.6 | gain | tg32 @614 | tg32 @921.6 | gain |
|---|---|---|---|---|---|---|---|
| Qwen2.5-0.5B-Instruct Q4_K_M | 463 MiB | 69.3 | 99.6 | **+44%** | 8.35 | 11.81 | **+41%** |
| Qwen2.5-0.5B-Instruct Q4_0 | 403 MiB | 62.8 | 90.6 | **+44%** | 10.62 | 15.14 | **+43%** |
| Qwen2.5-0.5B-Instruct Q8_0 | 639 MiB | 69.6 | 100.7 | **+45%** | 9.95 | 13.87 | **+39%** |
| Qwen2.5-0.5B-Instruct F16 | 1202 MiB | 76.3 | 106.4 | **+39%** | 3.04 | 4.38 | **+44%** |
| Llama-3.2-1B-Instruct Q4_K_M | 763 MiB | 28.0 | 40.4 | **+44%** | 3.46 | 5.04 | **+46%** |

The prompt and generation speed rise by 39 to 46% for a 50% higher GPU clock: **the GPU clock is the main limit at
these clocks**, so 921.6 MHz is worth enabling on a 4 A supply.

What the board did meanwhile (from the sampler in `jetson-bench-llama`, twice a second, five models each):

| | 614.4 MHz | 921.6 MHz (pinned) | automatic (cap 921.6) |
|---|---|---|---|
| GPU clock during the runs (mean of the five) | 614 MHz | 922 MHz | 846 MHz |
| 5 V input power (mean of the five) | 5.4 W | 7.5 W | 7.7 W |
| 5 V input power (highest sample) | 7.7 W | 11.1 W | 10.7 W |
| lowest input voltage | 4904 mV | 4776 mV | 4784 mV |
| GPU temperature (peak) | 44.5 C | 52.0 C | 54.0 C |
| CPU temperature (peak) | 46.0 C | 52.5 C | 55.5 C |
| fan PWM (peak, of 255) | 64 | 64 | 64 |

* The power daemon never lowered a cap during these runs (the GPU cap stayed at the profile maximum). The lowest
  input voltage, 4776 mV, is close to its 4750 mV threshold for the 20 W profile: a weaker or longer supply cable
  would make it step the clock down, which is what it is for.
* **Running the governor on its own (`simple_ondemand`, cap 921.6 MHz) gives the same speed as pinning 921.6 MHz**
  (within 1%), so there is no need to pin the clock: it averages 846 MHz because the load comes in bursts.
* A second 614 MHz run at the end gave the same numbers as the first (within 0.5%): no thermal or other drift
  within the session.
* The raw data, including every sampler summary, is in [docs/results/](results/).

### Sustained load: 16 minutes at the full GPU clock (4 rounds of the whole benchmark, automatic governor)

| Round | Q4_0 generation | GPU / CPU peak temperature | lowest input voltage | highest input power sample | fan PWM (of 255) |
|---|---|---|---|---|---|
| 1 | 15.15 tok/s | 55.5 / 56.5 C | 4768 mV | 11.1 W | 64 |
| 2 | 15.13 | 61.0 / 62.5 C | 4752 mV | 11.4 W | 64 |
| 3 | 15.14 | 65.5 / 66.5 C | 4736 mV | 11.8 W | 64 |
| 4 | 15.13 | 69.0 / 71.0 C | 4728 mV | 11.9 W | 64 |

* **Speed did not fall** over the 16 minutes and no round lowered the GPU cap; no reset, no nvgpu error or timeout
  in `dmesg`.
* **Temperature did not level off** within the 16 minutes (it rose about 4 C per round, from 43 C at the start): this
  is not a steady-state measurement. The kernel's thermal trip points are far higher (96.5 C and up), but a longer test
  with the same heatsink is needed before calling it safe for continuous use.
* **The fan stayed at PWM 64 of 255 (about 25%)** even at 70 C. The curve is the upstream device tree's; a more
  aggressive curve is untested.
* The input voltage fell to 4728 mV under load (idle 5.08 V), just below the power daemon's 4750 mV threshold for the
  20 W profile, and the daemon did not step the clock down: its rule needs the condition for 3 consecutive readings
  (150 ms), so these dips were shorter. A supply cable or connector with lower resistance would leave more margin.
* Raw data: [docs/results/](results/) (`llama-bench-soak1.json` .. `soak4.json`).

### Newer models: Qwen3.5, Gemma 4, EmbeddingGemma (2026-12-03)

Qwen3.5, Gemma 4 and EmbeddingGemma 2 are newer than the pinned llama.cpp `c82b798`, so this run used the
current master, **`c1d374661`** (build 12957), cross-built the same way (the pinned build was not tried on them)
(`LLAMA_COMMIT=c1d374661d60 ./build.sh llama`, which writes `out/llama-c1d37466/` and leaves the pinned build alone).
Same board and settings as above: `SUPPLY_W=20`, GPU governor automatic (cap 921.6 MHz), EMC 1600 MHz, 4 A supply, kernel 7.2.11,
`jetson-bench-llama` (`llama-bench -ngl 99 -p 128 -n 32 -r 3`). GGUF files: Unsloth's `Qwen3.5-*-Q4_K_M`, ggml-org's
`gemma-4-E2B-it-Q4_0`, `embeddinggemma-2-Q8_0` and `embeddinggemma-300M-Q8_0`.

| Model (GGUF) | File size | pp128 (tok/s) | tg32 (tok/s) | GPU clock (mean) | 5 V input (mean) | lowest input | GPU peak temp |
|---|---|---|---|---|---|---|---|
| Qwen3.5-0.8B Q4_K_M | 508 MiB | 68.6 | 8.51 | 877 MHz | 7.7 W | 4816 mV | 46 C |
| Qwen3.5-2B Q4_K_M | 1.19 GiB | 27.8 | 3.42 | 858 MHz | 7.9 W | 4792 mV | 51 C |
| Qwen3.5-4B Q4_K_M | 2.55 GiB | 10.8 | 1.67 | 843 MHz | 8.1 W | 4744 mV | 59 C |
| Gemma 4 E2B-it Q4_0 | 2.65 GiB | 52.9 | 3.76 | 772 MHz | 7.4 W | 4688 mV | 61 C |

Embedding models (prompt processing only; token generation does not apply), `llama-bench -p 128,512 -n 0 -r 3`:

| Model (GGUF) | Size | Parameters | pp128 (tok/s) | pp512 (tok/s) |
|---|---|---|---|---|
| EmbeddingGemma 2 Q8_0 | 280 MiB | 271 M | 220.1 | 240.1 |
| EmbeddingGemma 300M Q8_0 | 312 MiB | 308 M | 303.8 | 342.8 |

* Generation speed falls with model size, as with the older models: 8.5 tok/s for the 0.8B, 3.4 for the 2B and 1.7 for the
  4B. These runs use the automatic governor, so the clock was 772 to 877 MHz, not pinned at 921.6 MHz.
* **The 4 GB board is full with the two largest models** (Qwen3.5-4B Q4_K_M, Gemma 4 E2B Q4_0, both 2.5 to 2.7 GiB):
  `dmesg` logged a kernel out-of-memory kill during the session while `llama-bench` was running. The kill took the
  user's `systemd` manager, not `llama-bench`, and every run produced numbers, but there is no room left for a larger
  context or other programs next to them. Gemma 4 E2B also ran at a lower mean GPU clock (772 MHz) than the others.
* No model failed to load, and `dmesg` shows no nvgpu error or job timeout during the runs.
* Raw data: [docs/results/llama-bench-newmodels-auto.json](results/llama-bench-newmodels-auto.json) and
  [docs/results/llama-bench-embeddings.txt](results/llama-bench-embeddings.txt). Thinking mode of the Qwen3.5 models was not
  used (`llama-bench` measures raw speed, not answers); the output quality of these models was not evaluated.

### Earlier results (2026-12-01, GPU held at 537 to 614 MHz, memory at 1600 MHz)

| Model (GGUF) | Size | Prompt (pp128) | Generation (tg32) |
|---|---|---|---|
| Qwen2.5-0.5B-Instruct Q4_K_M | 463 MiB | 69.4 | 8.4 |
| Qwen2.5-0.5B-Instruct Q4_0 | 403 MiB | 62.8 | 10.7 |
| Qwen2.5-0.5B-Instruct Q8_0 | 639 MiB | 69.6 | 10.0 |
| Qwen2.5-0.5B-Instruct F16 | 1.17 GiB | 76.3 | 3.1 |
| Llama-3.2-1B-Instruct Q4_K_M | 763 MiB | 28.1 | 3.5 |

`llama-completion -ngl 99 -n 64 --temp 0` on Qwen2.5-0.5B Q4_K_M gives coherent text, identical
before and after the memory clock change.

## The memory clock is the biggest lever

With nothing configured, mainline leaves the memory controller (EMC) at the bootloader's 204 MHz
(`dmesg`: `tegra210-emc: no EMC timing table for ram code 0`). DRAM then runs at an eighth of its
speed. Getting it to 1600 MHz more than doubled token generation:

| | EMC 204 MHz | EMC 1600 MHz |
|---|---|---|
| Qwen2.5-0.5B Q4_K_M, generation | 3.6 | **8.4** |
| Qwen2.5-0.5B Q4_K_M, prompt | 38.6 | 69.4 |
| Llama-3.2-1B Q4_K_M, generation | 1.8 | **3.5** |
| Llama-3.2-1B Q4_K_M, prompt | 16.5 | 28.1 |

How it works is in [docs/MEMORY-CLOCK.md](MEMORY-CLOCK.md).

## What limits speed now

A plain CUDA streaming-read kernel reached **19.6 GB/s** (measured earlier, with the GPU at 537 to 614 MHz; copy 17.0 GB/s read+write; the
theoretical maximum is 25.6 GB/s), yet token generation moves only 4 to 6 GB/s of weights. Kernel launches cost
about 26 us each, which is not the limit either. What the 2026-12-03 runs add: **speed follows the GPU core clock
almost linearly** (+39 to +46% for +50%), for every quantisation including F16. At these clocks, then, llama.cpp's
kernels on this GPU are bound by GPU clock rate (execution and latency, not DRAM bandwidth). Together with the memory
clock result above, both clocks matter and neither alone is enough.

A statement in the first version of this file ("pinning the GPU at 614 MHz changed nothing") was **wrong as a general
claim**: that test could not show an effect because the 10 W cap kept the GPU between 537 and 614 MHz in both cases.

Not investigated: the software `dp4a` that `sm_53` lacks (quantised kernels) and per-operation overheads for these
small matrices as further causes. Profiling needs a tool that supports Maxwell (nsys/ncu do not). Open item.

## Problems found and fixed

1. **"resource already mapped".** llama.cpp's CUDA memory pool uses the driver's virtual-memory API
   (`cuMemMap`), which fails on the Nano. Build with `-DGGML_CUDA_NO_VMM=ON`. (The measured binary
   instead forced `info.devices[id].vmm = 0` in `ggml/src/ggml-cuda/ggml-cuda.cu`.)
2. **GPU job watchdog.** nvgpu kills any job that runs longer than `ch_wdt_init_limit_ms` (default
   7000 ms): dmesg shows `Job on channel N timed out` and an MMU fault, and llama.cpp aborts with
   "the launch timed out and was terminated". Llama-3.2-1B at batch 128 hit it; batch 32 and
   Qwen2.5-0.5B did not. `files/nvgpu-watchdog.service` raises the limit to 60 s at boot.
3. **Memory clock stuck at 204 MHz** (above).
4. **GPU limited to 614 MHz by the default 10 W profile.** Set `SUPPLY_W=20` for a 4 A supply (+40% speed).

## Not available

The image ships only the cuBLAS subset in nanoblas; TensorRT is not available for sm_53. NVIDIA's cuFFT works when added by hand, and
cuRAND, cuSPARSE, cuSOLVER, cuDNN and the real cuBLAS did not run on this driver (see [CUDA-LIBRARIES.md](CUDA-LIBRARIES.md)).
The `-ngl 0` numbers from earlier runs are not reported: this is a CUDA build and it still sends some
operations to the GPU, so they are not a real CPU baseline.
