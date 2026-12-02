# jetson-nano-ubuntu

A flashable **Ubuntu 26.04 LTS server** SD-card image for the original **NVIDIA Jetson Nano 4 GB**
(Tegra X1 / T210, Maxwell GM20B GPU, compute capability 5.3) with **CUDA 12.9** on a **mainline Linux
7.2 kernel**. NVIDIA stopped at JetPack 4.6 (Ubuntu 18.04, kernel 4.9, CUDA 10.2); this gets the board a
current distribution and a current CUDA toolkit.

## Why

The Jetson Nano is a capable little board that NVIDIA has abandoned: its last software (JetPack 4.6) is
Ubuntu 18.04 with kernel 4.9, long out of security support, and the board is sold as obsolete. Perfectly
working hardware ends up in a drawer or in the bin because the software stopped. **This project wants to
keep the Jetson Nano from becoming e-waste**: a current, supported distribution, a current kernel and a
current CUDA toolkit, so that the millions of boards already out there stay useful (as a home server, an
edge-AI box or a learning platform) for years more.

On the Nano itself (Jetson Nano 4 GB developer kit, booted from a USB SSD, `fastfetch` output):

```
ubuntu@jetson-nano
------------------
OS: Ubuntu 26.04 (Resolute Raccoon) aarch64
Host: NVIDIA Jetson Nano Developer Kit
Kernel: Linux 7.2.11-nano
Packages: 391 (dpkg)
Shell: bash 5.3.9
CPU: tegra210 (4) @ 1.55 GHz
Memory: 293.58 MiB / 3.78 GiB (8%)
Swap: 0 B / 3.78 GiB (0%)
Disk (/): 2.69 GiB / 146.62 GiB (2%) - ext4
CUDA: nvcc 12.9.86 (sm_53)
Memory clock: 1600 MHz     GPU: 537 MHz (Maxwell, 128 cores)
```

## This repository

This repository contains the scripts that build the image, not the image: the build downloads NVIDIA's
GPU userspace and CUDA from NVIDIA's servers (checked against pinned SHA-256 sums), so nothing of
NVIDIA's is redistributed here.

It is built on the research of [Kristianaaron/jetson-nano-omarchy](https://github.com/Kristianaaron/jetson-nano-omarchy),
which ported NVIDIA's GPU driver (nvgpu/nvmap, L4T R36) to mainline Linux 7.2 and worked out the
bootloader, device tree and CUDA details. This project packages that work as an Ubuntu server image. See
[Credits](#credits).

> **Unofficial and experimental.** Not affiliated with or supported by NVIDIA or Canonical. It runs a
> hand-patched kernel and out-of-tree GPU driver on a board its vendor has abandoned. Read
> [Known limitations](#known-limitations) before relying on it.

## Status

Tested on one board: a Jetson Nano Developer Kit **A02** (part 945-13450-0000-000), Ethernet, HDMI, 5 V
barrel-jack supply. The final image was tested booting from a **USB SSD** (the board's bootloader boots from
USB as well as from SD): flashed, first boot, one reboot, 1600 MHz memory clock, correct time.

| Works (measured on that board) | |
|---|---|
| Boot from SD card with the board's stock QSPI bootloader | yes, nothing is written to QSPI |
| Ubuntu 26.04 server, SSH, DHCP Ethernet, `chrony` time | yes |
| GPU driver (nvgpu), CUDA 12.9 `nvcc`, kernels for `sm_53` | yes |
| cuBLAS subset (`nanoblas`: GEMM, batched GEMM, TRSM), `gemm_test` | passes |
| llama.cpp on the GPU (Qwen2.5-0.5B Q4_0: 10.7 tok/s generation, 63 tok/s prompt) | yes, see [docs/BENCHMARKS.md](docs/BENCHMARKS.md) |
| Memory clock at 1600 MHz (2.3x faster generation than at the bootloader's 204 MHz) | yes, see [docs/MEMORY-CLOCK.md](docs/MEMORY-CLOCK.md) |
| First-boot resize to the card, zram swap, Ethernet LEDs, fan control with a 4-pin fan | yes |

The **B01** developer kit (revision `-100`) has a boot entry inherited from the upstream project; it is
**untested here**.

## What you need

* A Jetson Nano **4 GB** developer kit with its original QSPI bootloader (the one that boots L4T/JetPack 4.x
  from an SD card). The scripts never write QSPI.
* A microSD card of **8 GB or more** (the image grows to the card on first boot). A 5 V barrel-jack power
  supply, **4 A recommended**, with the **J48 jumper** fitted. Micro-USB power is not enough.
* To build: an **x86-64 Linux** machine with Docker, about **40 GB** of free disk, and an aarch64 emulator
  registered with the kernel (`docker run --privileged --rm tonistiigi/binfmt --install arm64`; the build
  tells you if it is missing). The privileged containers use loop mounts and `chroot`.

## Build

```sh
git clone <this repository> && cd jetson-nano-ubuntu
./build.sh                  # all stages (see the note on times below)
./build.sh rootfs cuda image   # or re-run only some stages
```

Times on a 14-core x86-64 PC with a fast connection: `rootfs`, `cuda` and `image` together took about
12 minutes (11m51s with the CUDA download; `cuda` and `image` alone took 4 minutes with the downloads
cached). The `kernel` and `nvgpu` stages are the long ones (a cross-build of the whole kernel) and were not
timed separately here. Stages can be re-run on their own; each starts from the previous stage's output.

Stages (each is one script in `scripts/`, run in a container):

| Stage | Script | Does |
|---|---|---|
| `fetch` | (build.sh) | clones the upstream project at the commit in `UPSTREAM_COMMIT` |
| `kernel` | `10-kernel.sh` | cross-builds Linux 7.2.11 + Tegra210 patches as an Ubuntu `.deb` |
| `nvgpu` | `20-nvgpu.sh` | cross-builds NVIDIA's `nvgpu` and `nvmap` as out-of-tree modules |
| `dtb` | `15-dtb.sh` | builds the device trees (the A02/B01 ones, with the NVMAP carveouts and the 1 MiB reservation that keeps the bootloader's DRAM data in RAM) |
| `rootfs` | `30-rootfs.sh` | `debootstrap` Ubuntu 26.04 arm64, installs kernel, modules, NVIDIA userspace and the services in `files/` |
| `cuda` | `40-cuda.sh` | adds CUDA 12.9.2, gcc-13 and nanoblas |
| `image` | `50-image.sh` | partitions, formats (legacy ext4 features) and compresses `out/jetson-nano-ubuntu-26.04.img.xz` |

`WORK`, `OUT` and `SRC` environment variables relocate the work, output and upstream-clone directories.
`./build.sh clean` removes `work/`.

## Flash

```sh
sudo scripts/flash.sh /dev/sdX          # asks you to type the device name; refuses mounted or system disks
```

or `xz -dc out/jetson-nano-ubuntu-26.04.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress`.
Check the device with `lsblk` first: **everything on it is erased**.

## First boot

1. Insert the card, connect HDMI, Ethernet and power.
2. **The first boot grows the root partition and filesystem to fill the card. This can take a while:
   about 10 minutes on a 256 GB card.** The screen shows the boot messages and
   `jetson-resize: ... Do not power off.` Do not power off or reset the board until the login prompt appears.
3. Log in as **`ubuntu` / `ubuntu`**; you are asked to change the password immediately. SSH is enabled, so
   `ssh ubuntu@<ip>` works as soon as the board has an address from your DHCP server.
4. **Reboot once more** after the first boot. The first boot cannot run the memory at full speed (it needs a
   device tree built from this board's own DRAM training, which the first boot creates); from the second boot
   the memory clock is 1600 MHz. If a boot with the faster memory ever hangs, the next boot rolls back to the
   safe entry by itself. Details: [docs/MEMORY-CLOCK.md](docs/MEMORY-CLOCK.md).

Boot menu (press a key on HDMI in the 5 s countdown): `cuda-a02` (default), `cuda-b01`, `nouveau-a02`
(open-source graphics fallback, no CUDA), plus `cuda-a02-emc` once the memory-clock device tree exists.

## Using it

```sh
nvcc -gencode arch=compute_53,code=sm_53 -o hello hello.cu     # g++-13 is the default host compiler
/usr/lib/nanoblas/gemm_test                                    # GEMM/TRSM against a CPU reference
jetson-build-llama                                             # build llama.cpp with CUDA (about 3 h on the Nano)
```

CUDA code must be built as `sm_53` machine code: the driver cannot JIT newer PTX, and there is no binary
compatibility between GPU architectures on Tegra. `cuDNN`, `cuFFT`, `cuSOLVER` and `TensorRT` are not
available for this GPU with CUDA 12.

### What is in the image

* Ubuntu 26.04 server (arm64, `resolute`), kernel `7.2.11-nano`, NVIDIA R36 GPU userspace, CUDA 12.9.2, nanoblas.
* **zram swap** (zstd, size = RAM) with `vm.swappiness=100`, because 4 GB is shared between the CPU and the GPU.
* **chrony with a plain NTP source**: the board has no battery-backed clock and Ubuntu's NTS default cannot
  fix a clock that is far off.
* **Ethernet LEDs** follow link and activity (`eth-leds.service`).
* **GPU watchdog raised** to 60 s so long kernels are not killed (`nvgpu-watchdog.service`).
* **Memory clock 1600 MHz** (`jetson-emc-dtb.service`).
* **Power policy**: clock caps matched to your supply (the upstream project's `jetson-nano-board`). The default
  profile assumes a 2 A (10 W) supply and caps the GPU at 614 MHz; with a 4 A supply set `SUPPLY_W=20` in
  `/etc/jetson-nano/power.conf` for up to 921 MHz.
* **Fan**: the header is 5 V and 4-pin. A 4-pin PWM fan is controlled from the temperature (starts at 38 C); a
  3-wire fan has no PWM input and always runs at full speed.

## Known limitations

* **Speed.** Token generation is limited by llama.cpp's kernels on this GPU rather than by memory (a plain
  CUDA read reaches 19.6 GB/s; generation uses 4 to 6 GB/s). Numbers and the investigation are in
  [docs/BENCHMARKS.md](docs/BENCHMARKS.md).
* **An extra silent reset on about one warm reboot in three** (reported upstream, not fixed here).
* **Power off halts the board but does not cut power** (upstream: the PMIC power-off is not in the device tree).
* **HDMI hot-plug and EDID reading do not work** on mainline: the mode is forced to 1280x720@60 and the monitor
  must be attached at power-on.
* **The `nouveau` fallback entry** is untested here and lacks nouveau's GPU firmware.
* **Only one board was tested**, and the B01 entry was not.
* The NVIDIA GPU driver is an out-of-tree port by a single upstream author; NVIDIA does not support this.
* Because it downloads from NVIDIA's servers at build time, a build can break if they move files; the pinned
  checksums then fail loudly.

More in [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Layout

| Path | |
|---|---|
| `build.sh` | stage driver (Docker) |
| `scripts/10..50-*.sh` | the build stages, run inside the container |
| `scripts/flash.sh` | writes the image to a card, with safety checks |
| `scripts/on-board/build-llama.sh` | builds llama.cpp for the Nano (installed in the image as `jetson-build-llama`) |
| `files/` | services and config installed into the image |
| `docs/` | memory clock, benchmarks, troubleshooting |
| `docker/Dockerfile` | the build environment (Ubuntu 26.04 with an aarch64 cross toolchain) |
| `UPSTREAM_COMMIT` | the upstream project commit this is built against |

## Credits

| Who | What | Licence |
|---|---|---|
| [Kristianaaron/jetson-nano-omarchy](https://github.com/Kristianaaron/jetson-nano-omarchy) | the mainline port: kernel config and patches (including the Tegra210 EMC driver changes), nvgpu/nvmap ports, device-tree nodes, board power policy, CUDA 12.9 and nanoblas packaging | MIT (scripts and docs); patches keep the licence of the code they modify |
| NVIDIA | nvgpu and nvidia-oot drivers (GPL-2.0); L4T firmware, GPU userspace and CUDA (NVIDIA licences, downloaded at build time, not included) | see above |
| [OE4T](https://github.com/OE4T) | maintained mirrors of NVIDIA's R36 drivers the ports start from | GPL-2.0 |
| Arch Linux ARM | `linux-aarch64` config and patches the kernel derives from | GPL-2.0 |
| Linux kernel and Ubuntu | kernel 7.2, Ubuntu 26.04 | GPL-2.0 and others |
| [llama.cpp](https://github.com/ggml-org/llama.cpp) | LLM benchmark workload | MIT |

## Licence

The scripts, services and documentation in this repository are MIT ([LICENSE](LICENSE)). The build
produces an image that contains software under many other licences (Linux GPL-2.0, Ubuntu packages,
NVIDIA's proprietary userspace and CUDA, whose licence texts are installed under
`/usr/share/doc/nvidia-l4t/` and `/opt/cuda/`). **Do not redistribute an image you built** without checking
that NVIDIA's licence terms permit it; sharing these scripts is fine.
