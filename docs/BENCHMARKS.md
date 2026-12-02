# LLM inference benchmarks (llama.cpp, CUDA, Jetson Nano 4 GB)

Measured on a Jetson Nano Developer Kit A02 running this image (kernel 7.2.11, nvgpu R36 port,
CUDA 12.9.2, nanoblas), 2026-12-01. GPU 537 to 614 MHz (the 10 W supply profile caps it at 614 MHz),
CPU governor `performance` at 1479 MHz, 4-pin PWM fan under automatic control, board at 40 to 45 C.

llama.cpp `c82b798`, built for `sm_53` (`-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=53`); the compile
takes about 3 h on the Nano itself.

## Results: all layers on the GPU, memory at 1600 MHz (`llama-bench -p 128 -n 32 -r 2`, tokens/s)

| Model (GGUF) | Size | Prompt (pp128) | Generation (tg32) |
|---|---|---|---|
| Qwen2.5-0.5B-Instruct Q4_K_M | 463 MiB | 69.4 | 8.4 |
| Qwen2.5-0.5B-Instruct Q4_0 | 403 MiB | 62.8 | **10.7** |
| Qwen2.5-0.5B-Instruct Q8_0 | 639 MiB | 69.6 | 10.0 |
| Qwen2.5-0.5B-Instruct F16 | 1.17 GiB | 76.3 | 3.1 |
| Llama-3.2-1B-Instruct Q4_K_M | 763 MiB | 28.1 | 3.5 |

`llama-completion -ngl 99 -n 64 --temp 0` on Qwen2.5-0.5B Q4_K_M gives coherent text, identical
before and after the memory clock change, at 8.34 tok/s generation.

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

A plain CUDA streaming-read kernel reaches **19.6 GB/s** (copy 17.0 GB/s read+write; the theoretical
maximum is 25.6 GB/s), so the hardware and the memory clock are fine. Kernel launches cost about
26 us each (57 to 85 us for launch plus synchronise), which is not the limit either. Yet token
generation moves only 4 to 6 GB/s of weights. Pinning the GPU at 614 MHz changed nothing.

Different weight formats all land in the same 3 to 6 GB/s range (Q4_0, Q8_0 and F16 included), so it is
not one slow kernel. The cause is not yet identified; candidates are the software `dp4a` that sm_53
lacks (quantised kernels) and per-operation overheads for these small matrices. Profiling needs a
tool that supports Maxwell (nsys/ncu do not), so it was not pursued. Open item.

## Problems found and fixed

1. **"resource already mapped".** llama.cpp's CUDA memory pool uses the driver's virtual-memory API
   (`cuMemMap`), which fails on the Nano. Build with `-DGGML_CUDA_NO_VMM=ON`. (The measured binary
   instead forced `info.devices[id].vmm = 0` in `ggml/src/ggml-cuda/ggml-cuda.cu`.)
2. **GPU job watchdog.** nvgpu kills any job that runs longer than `ch_wdt_init_limit_ms` (default
   7000 ms): dmesg shows `Job on channel N timed out` and an MMU fault, and llama.cpp aborts with
   "the launch timed out and was terminated". Llama-3.2-1B at batch 128 hit it; batch 32 and
   Qwen2.5-0.5B did not. `files/nvgpu-watchdog.service` raises the limit to 60 s at boot.
3. **Memory clock stuck at 204 MHz** (above).

## Not available

Only the cuBLAS subset in nanoblas exists; cuDNN, cuFFT and TensorRT are not available for sm_53.
The `-ngl 0` numbers from earlier runs are not reported: this is a CUDA build and it still sends some
operations to the GPU, so they are not a real CPU baseline.
