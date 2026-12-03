# Hardware video decode/encode and the camera

**Status: none of it is usable in this image.** Findings from one A02 board, 2026-12-03 (kernel 7.2.11).

## What the kernel has

| Block | State |
|---|---|
| NVDEC, VIC, NVJPG | The device-tree nodes exist and the mainline `tegra-nvdec`, `tegra-vic` and `tegra-nvjpg` drivers bind (`/sys/bus/platform/drivers/tegra-*`). The image ships **no firmware for them** (only `nvidia/tegra210/xusb.bin`); the kernel asks for `nvdec.bin`, `vic04_ucode.bin`, `nvjpg.bin`. |
| NVENC | The device-tree node exists, but this kernel has **no NVENC driver** (no `nvenc.c` in `drivers/gpu/drm/tegra`). |
| Camera (CSI/VI) | The device tree enables `vi` and `csi`, but `CONFIG_VIDEO_TEGRA` (the staging `tegra-video` driver) is **off** and no sensor nodes exist. `CONFIG_VIDEO_IMX219` is built. The ISP node is disabled and NVIDIA's ISP/Argus stack is closed and tied to the L4T kernel. Not tried (no camera to test with). |

## Decode test: hangs the board

Firmware from linux-firmware (`nvidia/tegra210/nvdec.bin`, `vic04_ucode.bin`, `nvjpg.bin`; same sizes as NVIDIA's L4T R32.7.6 copies)
was installed and `cyndis/vaapi-tegra-driver` (VA-API backend for the Tegra210 NVDEC/VIC, needs `#include <array>` added for GCC 15) was built on the board.

* `vainfo` loaded the driver and listed MPEG-2 and H.264 (Constrained Baseline, Main, High) as decodable.
* A first real decode (`ffmpeg -hwaccel vaapi` of a 720p MPEG-2 clip) **hung the board both times it was tried**: ping still
  answered, `sshd` stopped answering and a power cycle was needed. Nothing was logged: `dmesg -w` streamed to another
  machine showed no message after boot, and the previous boot's journal and `pstore` were empty.
* The cause is **unknown**: the (experimental, written for an older kernel interface) VA-API driver, the firmware load, or
  the kernel's Tegra210 NVDEC/VIC code. A serial console on the UART header would show what the kernel prints during the hang.
* Not one frame was decoded and no checksums were compared.
* Power cycles also lost unsynced files (a truncated shared library). The firmware was removed from the board afterwards and
  is **not** part of this image.

## Possible next steps (none done)

* Serial console to see the hang; then decide whether it is the driver, the firmware or the kernel.
* Camera: enable `CONFIG_VIDEO_TEGRA`, add a sensor (for example IMX219) to the device tree, check with `media-ctl` and
  `v4l2-ctl`. Raw Bayer only, debayering in software; the driver's own TODO lists RAW10 packed as missing for Tegra210.
* Encode needs a new kernel driver (the NVJPG one is described by its author as essentially a copy of the NVDEC driver) and
  userspace for it; none was found.
* Software encoding and decoding on the CPU (for example `ffmpeg` with x264) work as usual.
