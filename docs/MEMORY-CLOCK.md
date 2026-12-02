# Memory clock (EMC): 204 MHz to 1600 MHz

**Symptom.** `/sys/kernel/debug/clk/emc/clk_rate` reads `204000000` and `dmesg` has
`tegra210-emc ...: no EMC timing table for ram code 0` followed by `failed to get EMC timings from DT`.
The DRAM runs at an eighth of its speed. Everything that touches memory is slow, and LLM token
generation (which streams the weights every token) is about 2.3x slower than it should be.

**Cause.** The mainline EMC driver needs a table of DRAM timings. The stock bootloader trains the DRAM
on every boot and describes the result in its own device tree, in NVIDIA's vendor format
(`nvidia,tegra21-emc-table` nodes, with `nvidia,trained = <1>` and measured clock-tree values). The device
tree this image boots is read from the SD card, so the bootloader's trained copy is not used and the
card's copy carries neither tables nor training results.

**What is done.**

1. The kernel carries the upstream project's patch `0101-memory-tegra210-emc-vendor-trained-tables`, which
   makes the mainline driver read the vendor-format tables.
2. The tables, with this boot's trained values, are taken from the bootloader's own device tree. It stays
   in RAM at `0x83100000` (the bootloader loads our DTB at `0x83000000`, so it is not overwritten) and
   is only intact for the first minutes after boot, so the image's device tree **reserves** that megabyte
   (`cboot-dt@83100000`, `no-map`, see `files/cboot-dt-reserve.dtsi`) and it stays readable as root by
   mapping `/dev/mem` (a plain `read()` of a no-map region fails with `Bad address`; `mmap` works;
   `/proc/kcore` is the fallback for a device tree without the reservation). Check: the first four bytes are
   `d0 0d fe ed`.
3. They are inserted under `external-memory-controller@7001b000` of the DTB. The driver then raises the
   clock to 1600 MHz by itself during boot (`emc rate=1600000000`, no message in `dmesg`).

**Why per board.** The driver refuses any rate above 204 MHz unless the table says `trained = 1`
(`tegra210-emc-core.c`: `if (rate > 204000000 && !timing->trained) return -EINVAL;`). The vendor
device-tree file in NVIDIA's `nvidia-l4t-kernel-dtbs` package has the same tables with `trained = 0`
(the bootloader fills in the rest at boot), and with those the driver reports
`failed to set EMC rate to 1600000000 Hz: -22`. The training values are measured on the actual board, so
they are generated on the board and not shipped in the image.

**In this image.** Three services do it:

* `jetson-emc-dtb.service` (`files/jetson-emc-dtb`) reads the bootloader's table from RAM, builds
  `/boot/tegra210-p3450-0000-nano-emc.dtb`, adds a `cuda-a02-emc` entry and makes it the default. It never
  reboots by itself; it logs `REBOOT ONCE ...`. A guard file is written before the first boot with the new
  device tree: if that boot does not reach `jetson-emc-ok`, the next boot rolls back to the table-less entry
  and records `emc-disabled`.
* `jetson-nano-emc.service` (`emc-raise`, from the upstream project) is what actually **requests** 1600 MHz:
  the driver only allows the range 204 to 1600 MHz, it does not move the clock by itself. It writes
  `/sys/kernel/debug/emc/min_rate`, with its own marker file against a hang during the switch.
* `jetson-emc-ok.service` confirms the boot 90 s after startup, clears the guard and logs the clock it
  found. It says "confirmed" only at 1600 MHz and otherwise warns.

The first boot after flashing therefore runs at 204 MHz and the second at 1600 MHz. Found on real hardware
(USB SSD boot, 2026-12-02): the first image did not enable `jetson-nano-emc.service`, so the tables were
installed and the clock stayed at 204 MHz while the boot was reported as confirmed.

**Risk.** Switching DRAM frequency is delicate. If a board hangs during the switch, choose the
fallback entry (`cuda-a02`) in the boot menu, which uses the table-less DTB and stays at 204 MHz.

**Verification (A02, 2026-12-01).**

```
emc rate=1600000000            # /sys/kernel/debug/clk/emc/clk_rate
GPU streaming read  19.6 GB/s  # measured at 1600 MHz; not measured at 204 MHz
```

Generated text is identical before and after the change (`--temp 0`).

**Verification of the flashed image (A02, USB SSD, 2026-12-02).** First boot: resize, tables installed,
`REBOOT ONCE` logged, clock 204 MHz. After one reboot: `clk_rate` 1600000000 with no manual step,
`gemm_test` passes, no failed units. The same check on an older build showed 204 MHz (see above).
