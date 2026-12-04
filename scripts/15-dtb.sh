#!/bin/bash
# Stage 1b (container): the device trees for the boot entries, from the kernel tree built in stage 1.
#   A02 dev kit (945-13450-0000-000): mainline's tegra210-p3450-0000
#   B01 dev kit (945-13450-0000-100): the upstream project's overlay on p3450
# The A02 one also gets the fan tach interrupt (files/fan-tach.dtsi, docs/FAN.md).
# Each gets (1) the nvmap carveout node that CUDA allocates through and (2) a reservation of the megabyte
# where the bootloader leaves its trained DRAM tables (docs/MEMORY-CLOCK.md). They deliberately carry NO EMC
# tables: those are board-specific and are added on the board by jetson-emc-dtb.
#   in : /work/kernel/linux-7.2   out: /out/dtb
set -euo pipefail
K=/work/kernel/linux-7.2; D=$K/arch/arm64/boot/dts/nvidia; B=/src/images/mainline-kernel/b01; F=/repo/files
[ -f "$K/.config" ] || { echo "run the kernel stage first" >&2; exit 1; }
mkdir -p /out/dtb; cd "$K"
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
printf '#include "tegra210-p3450-0000.dts"\n' > $D/tegra210-p3450-0000-nano.dts
cat "$B/nvmap-carveouts.dtsi" "$F/cboot-dt-reserve.dtsi" "$F/fan-tach.dtsi" >> $D/tegra210-p3450-0000-nano.dts
cp "$B/tegra210-p3448-0002-p3449-0000-b00.dts" $D/
grep -q nvidia,carveouts $D/tegra210-p3448-0002-p3449-0000-b00.dts || cat "$B/nvmap-carveouts.dtsi" >> $D/tegra210-p3448-0002-p3449-0000-b00.dts
cat "$F/cboot-dt-reserve.dtsi" >> $D/tegra210-p3448-0002-p3449-0000-b00.dts
for t in tegra210-p3450-0000-nano tegra210-p3448-0002-p3449-0000-b00; do
  grep -q "$t.dtb" $D/Makefile || echo "dtb-\$(CONFIG_ARCH_TEGRA_210_SOC) += $t.dtb" >> $D/Makefile
  make DTC_FLAGS="-@" nvidia/$t.dtb 2>&1 | grep -v Warning || true
  dtc -q -I dtb -O dts -o /tmp/chk.dts $D/$t.dtb 2>/dev/null
  grep -q nvidia,carveouts /tmp/chk.dts   || { echo "$t.dtb lacks the nvmap carveout node" >&2; exit 1; }
  grep -q 'cboot-dt@83100000' /tmp/chk.dts || { echo "$t.dtb lacks the bootloader-DT reservation" >&2; exit 1; }
  ! grep -q 'tegra21-emc-table' /tmp/chk.dts || { echo "$t.dtb unexpectedly carries EMC tables" >&2; exit 1; }
  if [ "$t" = tegra210-p3450-0000-nano ]; then grep -q 'pulses-per-revolution' /tmp/chk.dts || { echo "$t.dtb lacks the fan tach" >&2; exit 1; }; fi
  cp $D/$t.dtb /out/dtb/
done
echo "dtb stage done:"; ls -la /out/dtb
