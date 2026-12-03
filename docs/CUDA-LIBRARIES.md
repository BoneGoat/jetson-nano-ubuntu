# CUDA libraries on the Nano's GPU (sm_53)

Which of NVIDIA's CUDA 12.9 libraries run on this GPU with this image's driver (L4T R36.4.7 userspace, mainline kernel
7.2.11)? Tested on 2026-12-03 on an A02 with small programs, built on the PC and run on the Nano; the sources are in
[tests/cuda-libs/](../tests/cuda-libs/), the raw output in [docs/results/cuda-libs-test.txt](results/cuda-libs-test.txt).
The libraries are NVIDIA's `linux-sbsa` redistributables (`developer.download.nvidia.com/compute/cuda/redist/`) and cuDNN
9.10.2 for CUDA 12; **the image does not install any of them** except the nanoblas stand-in for cuBLAS.

| Library | Result on the Nano | Notes |
|---|---|---|
| nanoblas (cuBLAS subset) | works | GEMM, batched GEMM, TRSM (`gemm_test`), what the image ships |
| **cuFFT 11.4.1.4** | **works** | 1000-point complex FFT matches a direct DFT to 2.5e-5 |
| cuBLAS 12.9.2.10 (NVIDIA's real one) | fails | `cublasCreate`: "the resource allocation failed" |
| cuRAND 10.3.10.19 | fails | generator creation works, every generation call returns `CURAND_STATUS_LAUNCH_FAILURE` (all five generator types) |
| cuSPARSE 12.5.10.65 | fails | `cusparseCreate` returns "not initialized" |
| cuSOLVER 11.7.5.82 | cannot load | needs `cublasSetEnvironmentMode` from the real cuBLAS; nanoblas does not export it |
| cuDNN 9.10.2.21 | fails | `cudnnCreate` works, a 3x3 convolution forward returns `CUDNN_STATUS_EXECUTION_FAILED` for all three algorithms tried |
| Triton | not tested | its README lists NVIDIA compute capability 8.0+ as the supported hardware; this GPU is 5.3 |

## What was found out about why

These are observations; the causes for each library are **not proven**.

* **Only `sm_53` machine code runs.** A trivial kernel built with nvcc 12.9 for `sm_53` runs; the same kernel built for `sm_50`
  or `sm_52` is rejected with "no kernel image is available", and PTX (even `compute_53`) is rejected with "the provided PTX
  was compiled with an unsupported toolchain" (this driver's JIT is older than nvcc 12.9). NVIDIA's libraries carry no
  `sm_53` code at all: cuRAND, cuSOLVER, real cuBLAS and cuDNN contain `sm_50` code (and PTX only for the newest GPUs), which this
  driver will not load. That is consistent with their failing, but cuFFT, which has only `sm_52` code, works anyway; that is
  **unexplained**. cuSPARSE has `sm_50` and `sm_52` code plus PTX for them and still fails to initialise (whether this driver can JIT that PTX was not tested), so for it the cause is unknown.
* **No stream-ordered allocator.** `cudaDeviceGetAttribute(MemoryPoolsSupported)` is 0 and `cudaMallocAsync` returns "operation
  not supported" (`cudaMallocManaged` and mapped host allocations work). The libraries embed their own copy of the CUDA runtime
  statically, so this cannot be patched from outside with a preload shim.
* The official PyTorch aarch64 `+cu126` wheel contains only `sm_80` and `sm_90` kernels and no PTX, so it cannot run on this GPU.

## What it means

* Code that needs a library from this table other than nanoblas and cuFFT has to be built for `sm_53` itself or avoid the library.
  llama.cpp and NeMo-Speech.cpp (ggml) work because ggml compiles its own kernels for `sm_53` and only needs nanoblas's GEMM.
* A PyTorch built from source for `sm_53` would compile its own kernels, so those would load; what it would lose is everything
  that calls cuRAND, cuSPARSE, cuSOLVER or cuDNN. Whether the rest works (matmul through nanoblas, `torch.fft` through cuFFT)
  has **not** been tested; no PyTorch build was attempted.
