#!/bin/bash
# Fan speed of the Jetson Nano: PWM duty (hwmon pwmfan) and RPM from the tachometer.
# The fan header's tach pin is Tegra GPIO PZ2 (gpiochip0 line 202, found on an A02 by watching which line toggles with the
# fan; it scales with the PWM duty). The kernel's pwm-fan driver has no tach input in this device tree, so the pulses are
# counted here with gpiomon for a moment. RPM = pulses per second * 60 / PULSES_PER_REV (2 for almost every 4-pin fan).
#   jetson-fan [seconds]    default 1.5 s;   PULSES_PER_REV=n to change the assumption;   --short prints one line without the label
LINE=202; PPR=${PULSES_PER_REV:-2}; short=0; secs=1.5
for a in "$@"; do case $a in --short) short=1;; *) secs=$a;; esac; done
H=; for h in /sys/class/hwmon/hwmon*; do [ "$(cat $h/name 2>/dev/null)" = pwmfan ] && H=$h; done
duty=; [ -n "$H" ] && duty=$(( $(cat $H/pwm1) * 100 / 255 ))
# With the tach interrupt in the device tree (files/fan-tach.dtsi) the kernel reports RPM itself: no counting, no root.
if [ -n "$H" ] && [ -r "$H/fan1_input" ]; then
  rpm=$(cat "$H/fan1_input"); note=; [ "$rpm" -eq 0 ] && note=" (stopped or too slow to count)"
  if [ "$short" = 1 ]; then echo "${duty:-?}% duty, ${rpm} RPM${note}"; else echo "Fan: ${duty:-?}% duty, ${rpm} RPM${note} (hwmon fan1_input)"; fi
  exit 0
fi
[ "$(id -u)" -eq 0 ] || { echo "Fan: ${duty:-?}% duty (no RPM: counting the tach pulses needs root, run with sudo; or boot a device tree with the fan tach, docs/FAN.md)"; exit 0; }
command -v gpiomon >/dev/null || { echo "Fan: ${duty:-?}% duty (gpiod not installed, no RPM)"; exit 0; }
out=$(timeout -s INT "$secs" stdbuf -oL gpiomon -c gpiochip0 -e rising -- $LINE 2>&1)
n=$(grep -c rising <<<"$out")
if grep -qi 'busy\|denied\|cannot\|unable' <<<"$out" && [ "$n" -eq 0 ]; then echo "Fan: ${duty:-?}% duty (tach line busy or not readable)"; exit 0; fi
rpm=$(python3 -c "print(round($n/$secs*60/$PPR))" 2>/dev/null || echo "$(( n * 60 / PPR ))")
note=; [ "$n" -le 1 ] && { rpm=0; note=" (stopped or too slow to count)"; }
if [ "$short" = 1 ]; then echo "${duty:-?}% duty, ${rpm} RPM${note}"; else echo "Fan: ${duty:-?}% duty, about ${rpm} RPM${note} (${n} tach pulses in ${secs} s, assuming ${PPR} pulses per revolution)"; fi
