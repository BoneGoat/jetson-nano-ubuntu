# Troubleshooting

Every item below was met while bringing the image up on an A02 developer kit. The Nano has no serial
console by default, so most of these showed up as "logo, then a black screen". If you have a 3.3 V USB
serial adapter, the carrier board's debug UART header (115200 8N1, see NVIDIA's carrier-board documentation for the pinout) shows the kernel log. The image logs to it (`console=ttyS0,115200n8`).

## Boot stops at the NVIDIA logo, then black, no network lights

The kernel never got going. Causes found, in the order they were hit:

1. **Initramfs over about 14 MiB.** The Nano's U-Boot loads the ramdisk at `0x83200000` and the kernel
   at `0x84000000`, so a bigger initramfs is overwritten by the kernel. Ubuntu's default for a big kernel
   with all modules is 25 MiB. The build slims it (modules=list, zstd -19, unneeded hooks diverted away
   with `dpkg-divert`) and fails if the result is over 12 MiB.
   If you change the package set, check `ls -la /boot/initrd.img-*`.
2. **zstd missing in the rootfs.** `mkinitramfs` then silently falls back to gzip and the result is
   much bigger. The build checks that the initramfs is zstd-compressed.
3. **No USB firmware in the initramfs.** The XHCI driver is built into the kernel and wants
   `nvidia/tegra210/xusb.bin` before the root filesystem exists; the keyboard and USB Ethernet do not work
   without it. The stock initramfs hook adds it when the file is installed in the rootfs.
4. **`i2c-tegra` missing.** It must be in the initramfs (`/etc/initramfs-tools/modules`) to reach the PMIC.
5. **ext4 features the bootloader cannot read.** The 2016 bootloader needs the legacy feature set; the
   image is made with `mke2fs -O ^metadata_csum,^64bit,^orphan_file,...`. A filesystem created by a
   current `mkfs.ext4` will not boot.

## Boots, but no network

* **The clock is wrong.** There is no battery-backed clock, so the board starts in the past. Ubuntu 26.04's
  default `chrony` sources use NTS, which needs valid time for its TLS handshake and so can never fix
  the clock. The image adds a plain NTP source (`/etc/chrony/sources.d/plain-ntp.sources`).
  Check with `chronyc tracking` and `date`. A wrong clock also makes `apt` fail with certificate errors.
* **The cable LEDs stay dark.** The Realtek driver registers three LEDs but leaves them off; the
  `eth-leds` service sets them to follow link and activity. The link itself is unaffected.

## First boot seems stuck for ten minutes

It is growing the root partition and filesystem to the size of the card (`firstboot-resize.service`).
On a 256 GB card this takes **about 10 minutes**; the screen shows the boot messages and
`jetson-resize: ... Do not power off.` Wait for the login prompt. Cutting power during the resize
can corrupt the filesystem (re-flash if it does).

## Memory clock

`cat /sys/kernel/debug/clk/emc/clk_rate` should print `1600000000` from the second boot on (see
[MEMORY-CLOCK.md](MEMORY-CLOCK.md)). If it prints `204000000`: `sudo /usr/lib/jetson-nano/jetson-emc-dtb status`
and `journalctl -u jetson-emc-dtb`. If a boot with the 1600 MHz memory clock hangs, the board resets and
the next boot rolls back automatically to the 204 MHz entry; you can also pick the `cuda-a02` entry in the
boot menu (any key during the 5 s countdown on HDMI).

## CUDA

* `nvcc` says "unsupported GNU version": use `NVCC_CCBIN=/usr/bin/g++-13` (the profile script sets it) or
  `-ccbin g++-13`. CUDA 12.9 supports host GCC up to 14.
* "no kernel image is available for execution on the device": build for `sm_53` as machine code
  (`-gencode arch=compute_53,code=sm_53`). The driver cannot JIT newer PTX and there is no sm_50 to sm_53
  binary compatibility on Tegra.
* cuDNN, cuFFT, cuSOLVER, TensorRT: not available for this GPU with CUDA 12 (only the cuBLAS subset in nanoblas).
* `nvgpu: Job on channel N timed out` in `dmesg` and "the launch timed out and was terminated": a kernel ran
  longer than the GPU watchdog. `nvgpu-watchdog.service` raises the limit from 7 s to 60 s; check
  `sudo cat /sys/kernel/debug/gpu.0/ch_wdt_init_limit_ms`.
* llama.cpp "CUDA error: resource already mapped": build with `-DGGML_CUDA_NO_VMM=ON` (`jetson-build-llama` does).

## Reboots and resets

* About one warm reboot in three resets a second time shortly after start-up, then boots normally.
  This is an upstream issue not fixed here.
* **Power off does not cut power** (upstream reports the PMIC power-off is not in the device tree yet): the
  board halts with the LEDs on. Unplug it.
* Power: the upstream project recommends a 5 V 4 A barrel-jack supply with the J48 jumper fitted, and reports
  that micro-USB power browns the board out under load. See the README.

## Display

HDMI hot-plug and EDID reading do not work on the mainline kernel yet. The video mode is forced to
1280x720@60 on the kernel command line (`video=HDMI-A-1:1280x720@60e`); the monitor must be connected at
power-on. Change the mode in `/boot/extlinux/extlinux.conf`.

## Fan

The header is 5 V, 4-pin (GND, 5 V, tach, PWM). A **4-pin PWM fan** is controlled automatically (starts at
38 C, three speed steps). A **3-wire fan** has no PWM input and always runs at full speed. The kernel does not
read the tach wire, so there is no RPM value.

## "power-limit: no GPU devfreq device: GPU cap not applied" in the journal

Normal. The GPU's devfreq node (`/sys/class/devfreq/57000000.gpu`, where the clock caps live) only appears once the GPU
is first used (run any CUDA program, for example `/usr/lib/nanoblas/gemm_test`). The daemon picks it up then, and a udev
rule applies the cap the moment the node appears.

## llama.cpp built for the PC runs nothing on the Nano / "cannot open shared object"

Use the cross-built tarball (`./build.sh llama`), unpack it and run with `LD_LIBRARY_PATH=<dir>`; the binaries look for
CUDA in `/opt/cuda/lib64`. A llama.cpp built without `-DGGML_CUDA_NO_VMM=ON` fails with "resource already mapped".

## `llama-completion` hangs in a script or over SSH

It waits for input on stdin: add `-no-cnv </dev/null`.

## A driver says "Failed to load firmware ... (-2)" although the firmware package is installed

Ubuntu stores firmware as `.zst` (often as symlinks). The current kernel reads `.zst` directly (checked with the `ath10k`
firmware); a kernel without `CONFIG_FW_LOADER_COMPRESS_ZSTD=y` only reads `.xz`. Check `zcat /proc/config.gz | grep FW_LOADER_COMPRESS`
(or `/boot/config-*`), and if the option is off decompress what the driver asks for:
`sudo jetson-firmware-unzst <path under /lib/firmware without .zst>`, then reload the driver.

