#!/bin/bash
# GPU load, clock and temperature of the Jetson Nano (nvgpu). btop has no backend for this GPU (it needs NVML).
#   jetson-gpu          one line, now
#   jetson-gpu -w [s]   repeat every s seconds (default 1)
# The load file reports 0-1000 (1000 = 100 %), as on NVIDIA's own Jetson tools.
G=/sys/devices/platform/57000000.gpu; D=/sys/class/devfreq/57000000.gpu
line() {
  local l f t z
  l=$(cat $G/load 2>/dev/null) || { echo "GPU: not available (nvgpu not loaded?)"; return 1; }
  f=$(cat $D/cur_freq 2>/dev/null); t=
  for z in /sys/class/thermal/thermal_zone*; do
    [ "$(cat $z/type 2>/dev/null)" = gpu-thermal ] && t=$(( $(cat $z/temp) / 1000 ))
  done
  [ -n "$t" ] && t="$t C" || t=n/a
  printf 'GPU: load %d%%  clock %d MHz  temp %s\n' $(( l / 10 )) $(( ${f:-0} / 1000000 )) "$t"
}
case ${1:-} in
  -w) while :; do line; sleep "${2:-1}"; done ;;
  *)  line ;;
esac
