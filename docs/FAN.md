# Fan speed (tachometer)

**Status (A02 dev kit with a 4-pin fan on the board's fan connector, 2026-12-04).** The fan's RPM can be read, but not through
the kernel: `sensors` shows only the PWM duty (`pwm1`, hwmon `pwmfan`), because the device tree's `pwm-fan` node has no tach input
(NVIDIA's own device tree for this board has none either, and the mainline `pwm-fan` driver only reports RPM when it is given an
`interrupts` property).

* **The tach pin is Tegra GPIO PZ2** (`gpiochip0`, line 202). Found by watching which line toggles while the fan spins; PZ1
  (SD card detect) did not toggle. The pulse rate follows the PWM duty. `jetson-fan` (installed as `/usr/local/bin/jetson-fan`,
  source `scripts/on-board/jetson-fan.sh`) counts the pulses with `gpiomon` for 1.5 s: RPM = pulses per second x 60 / 2.
  The 2 pulses per revolution is the usual value for a 4-pin fan and is an assumption (`PULSES_PER_REV=n` changes it).
* The login screen (`/etc/update-motd.d/05-jetson-stats`) shows the duty and, when the kernel provides `fan1_input`, the RPM (a plain sysfs read, no measurable cost). Counting pulses with `gpiomon` at login had made it about 0.7 s slower, so that approach was dropped.
* **The fan used for these measurements is a 12 V fan on the board's 5 V header** (a 5 V fan was on order), so it runs underpowered and the numbers below say little about a proper 5 V fan.
* **Measured on this board** with the kernel's `fan1_input` (8 s at each duty); the 64 and 48 rows from counting pulses with `gpiomon`:

  | PWM (0-255) | RPM | tach interrupts per second |
  |---|---|---|
  | 255 | 2228 | 73 |
  | 128 | 909 | 30 |
  | 96 | 439 | 14 |
  | 64 | about 130 (near stall; 0 when starting from standstill) | about 4 |
  | 48 | 0 | 0 |

* The device tree's thermal levels are 0, 64, 128 and 255; with this 12 V fan the first level (64, 25%) leaves it stopped or crawling. Recheck with the 5 V fan before changing the levels.
  At 57-61 C under Frigate the fan was not turning.
* **RPM in `sensors`:** `files/fan-tach.dtsi` adds `interrupts-extended = <&gpio TEGRA_GPIO(Z, 2) IRQ_TYPE_EDGE_FALLING>` and
  `pulses-per-revolution = <2>` to the A02 device tree's `pwm-fan` node (built by `scripts/15-dtb.sh`); the mainline `pwm-fan` driver then
  reports `fan1_input`, which lm-sensors shows and `jetson-fan` reads (no root needed). With the tach claimed by the kernel, counting
  pulses with `gpiomon` stops working (the line is busy), so `jetson-fan` prefers `fan1_input` when it exists. Without root and without
  that device tree, `jetson-fan` prints the duty only: `/dev/gpiochip0` is root-only.
