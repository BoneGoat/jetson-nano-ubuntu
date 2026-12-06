# M.2 Key E Wi-Fi: status and what is known

Three cards have been tried in the slot (Developer Kit A02): an Intel AC 9260 (not working, below), an **Intel 8260NGW**
(the board did not boot) and a **Qualcomm Atheros QCA6174** (driver and firmware load, radio untested; next section).

## Other cards (2026-12-06)

* **Qualcomm Atheros QCA6174 (`168c:003e`, `ath10k_pci`): the card is found at boot and the driver binds.** `lspci` shows it as `01:00.0`
  with no rescan needed and register reads work (no `Response decoding error`), so the slot and the Tegra PCIe controller are fine with it.
  The first boot failed only on firmware (`Failed to find firmware-N.bin ... from ath10k/QCA6174/hw3.0`). After
  `sudo apt install linux-firmware-qualcomm-wireless iw wpasupplicant` and `modprobe -r ath10k_pci; modprobe ath10k_pci`
  the driver reported `firmware ver WLAN.RM.4.4.1-00309`, a `wlan0` interface appeared, and nothing hung. The kernel loads Ubuntu's `.zst`
  firmware directly (`CONFIG_FW_LOADER_COMPRESS_ZSTD=y` is in the current kernel); `jetson-firmware-unzst` is not needed.
  **Not shown:** scans found **zero networks** (2.4 GHz channels included). No antennas were connected, so that is expected; the radio
  is untested. The regulatory country stayed `00` after `iw reg set SE` (not investigated). The image does not ship this firmware yet.
* **Intel 8260NGW: the board did not boot.** After the card was fitted the Nano never became reachable on the network. The board's journal
  has no boot from that attempt, so it stopped before userspace. Nothing else is known: no serial console was attached, so it is not
  known if the card, the slot or the Tegra PCIe link-up is to blame.

## Intel AC 9260

**State: not working.** Investigated on 2026-12-03 on a Developer Kit A02 with an Intel Wireless-AC 9260 (`8086:2526`)
in the M.2 Key E slot. This is the record of what was tried so the next attempt starts from facts.

## What happens

1. The card's **Bluetooth** part is a USB device (`8087:0025`) and enumerates; `btusb` binds and logs
   `hci0: Bootloader revision ...` but no firmware (`intel/ibt-18-16-1.sfi`) is installed, so it stays in bootloader mode.
2. The **Wi-Fi** part is on the PCIe root port `0000:00:01.0` (controller port 0, four lanes configured, the slot uses one).
   At boot the port's link comes up (`lspci -vv -s 00:01.0`: `DLActive+`, `Speed 2.5GT/s, Width x1`, `PresDet+`) but
   **no device is found on bus 01**.
3. After boot, `echo 1 > /sys/bus/pci/rescan` **does find it** (`01:00.0 Network controller [8086:2526]`, configuration space reads
   work) and `iwlwifi` binds, then fails: `HW_REV=0xFFFFFFFF, PCI issues?`, with
   `tegra-pcie 1003000.pcie: Response decoding error` and `FPCI address: 13100028`. Every memory read of the card's BAR0
   returns `0xffffffff`.

## Evidence gathered

* `Response decoding error` is the Tegra AFI interrupt **code 7, FPCI decode error**: the controller decided that no root
  port claims the address. Nothing is reported as aborted by the card (device status, AER and the root port's
  secondary-status bits are all clean), so the card is not answering with UR/CA.
* The Ethernet chip behind port 1 (`00:02.0`, window `13000000-130fffff`) works through the same controller, so the AFI's
  address translation (`AFI_AXI_BAR3 = 0x13000000/0xd000`, `AFI_FPCI_BAR3 = 0x130001`) is right.
* After hot-adding the card the root port's **memory window registers held the "no window" values** (`MEMORY_BASE=0xfff0`,
  `MEMORY_LIMIT=0x0000`) although the kernel's resource tree had `13100000-131fffff`, and the port's command register had
  **`Mem-`**. Writing them by hand (`setpci -s 00:01.0 MEMORY_BASE=0x1310 MEMORY_LIMIT=0x1310 COMMAND=0x0006:0x0006`) made
  the registers correct, **and the read still fails**.
* A secondary-bus reset of the port (`BRIDGE_CONTROL` bit 6) followed by `remove` and `rescan` does not help.
* Clearing `CLKREQ_EN` in `AFI_PEX0_CTRL` (NVIDIA's device tree sets `nvidia,disable-clock-request` for this port, mainline
  always sets the bit) does not help either.

## Likely contributing causes, not yet confirmed

* **No settle time after link-up.** `tegra_pcie_port_check_link()` in `drivers/pci/controller/pci-tegra.c` returns the moment the
  link is up, and the first configuration read follows immediately. A card gets about 100 ms after link-up; this one is
  evidently not ready then, which would explain "absent at boot, present on rescan". A patch adding a delay is the obvious
  first kernel change (not built or tested).
* Something the NVIDIA kernel does for this port that mainline does not (its device tree has per-port `prod-settings` for the
  root port registers `0xe84..0xeb0` and `nvidia,disable-aspm-states = <0x0f>`; the Ethernet port also has an enable GPIO).

## Firmware (also missing) and a kernel limitation

The image has no Intel firmware: `/lib/firmware` holds only the GPU, Ethernet and Tegra USB files. The 9260 needs
`iwlwifi-9260-th-b0-jf-b0-*.ucode` for Wi-Fi and `intel/ibt-18-16-1.sfi` for Bluetooth, both in Ubuntu's
`linux-firmware-intel-wireless` package (about 100 MB installed). Even with the register problem solved, the Wi-Fi would not work
without it; the current failure comes earlier than the firmware load, so Wi-Fi firmware loading itself is untested.

**Compressed firmware.** Ubuntu ships firmware as `.zst` files (often symlinks to another `.zst`). The first kernel of this project
decompressed `.xz` only (`# CONFIG_FW_LOADER_COMPRESS_ZSTD is not set`), so a driver asking for `intel/ibt-18-16-1.sfi` got
`Failed to load Intel firmware file ... (-2)` although the package was installed, and the Intel Bluetooth tests below needed
`jetson-firmware-unzst` (`scripts/on-board/firmware-unzst.sh`, in the image), which decompresses the files you name, through the symlinks.
The kernel config now sets `CONFIG_FW_LOADER_COMPRESS_ZSTD=y` (`files/config.jetson-ubuntu`). **Tested:** with that kernel the `ath10k`
driver loaded `firmware-6.bin.zst` and `board-2.bin.zst` of a QCA6174 card straight from the package, without `jetson-firmware-unzst`.
**Not tested:** the Intel Bluetooth firmware with the new kernel (the commands below were run before the change; the
`jetson-firmware-unzst` line should now be unnecessary), and `.zst` symlinks beyond the ones in the Qualcomm package.
The tool stays in the image for kernels without the option.

## Bluetooth: works as a controller (tested 2026-12-03)

```sh
sudo apt install linux-firmware-intel-wireless bluez
sudo jetson-firmware-unzst intel/ibt-18-16-1.sfi intel/ibt-18-16-1.ddc   # needed on the earlier kernel; see 'Compressed firmware' above
sudo modprobe -r btusb && sudo modprobe btusb
hciconfig        # hci0: UP RUNNING, a real BD address; dmesg: "Firmware loaded", "Device booted"
```

The controller came up with firmware revision 0.1 build 201 and `bluetoothctl` reported it powered. **What is not shown:** a
15-second discovery scan found no devices, which may only mean that no antenna is connected to the M.2 card (it has almost no
range without one) or that nothing was advertising nearby. No device was paired and no data was transferred, so the radio
itself is **untested**.

## To reproduce

```sh
sudo apt install pciutils
sudo lspci -vv -s 00:01.0 | grep -E 'LnkSta|Control:|Memory behind'
echo 1 | sudo tee /sys/bus/pci/rescan ; sudo dmesg | tail -15
```

## If you want a working Wi-Fi today

A USB Wi-Fi adapter with an in-kernel driver does not depend on any of this: it needs `linux-firmware` (or the matching
`linux-firmware-*` package), `wpasupplicant` or `iw` and a netplan Wi-Fi stanza. None of that is installed in the image,
and no USB adapter has been tested.
