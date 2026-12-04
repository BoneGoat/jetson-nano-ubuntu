#!/bin/bash
# Runs Frigate in Docker with host networking. Credentials come from the environment only.
#   CAM_PASS (required)  shared password;  CAM_USER (default admin)
#   per-camera overrides: CAM_USER_<NAME>, CAM_PASS_<NAME>, CAM_HOST_<NAME>  (NAME = CAM1, CAM2, CAM3)
# usage: CAM_PASS=... ./run-frigate.sh   (run as a normal user; it calls sudo docker itself)
# stop:  sudo docker rm -f frigate
set -euo pipefail
: "${CAM_PASS:?set CAM_PASS}"
D=${FRIGATE_DIR:-/home/ubuntu/frigate}; mkdir -p "$D/config" "$D/media"
cp "$(dirname "$0")/config.yml" "$D/config/config.yml"
ENVF=$(mktemp /dev/shm/frigate-env.XXXXXX); chmod 600 "$ENVF"; trap 'shred -u "$ENVF"' EXIT
{ for spec in cam1:192.0.2.1 cam2:192.0.2.2 cam3:192.0.2.3; do
    n=${spec%%:*}; N=${n^^}; h=${spec#*:}
    u=CAM_USER_$N; p=CAM_PASS_$N; ho=CAM_HOST_$N
    echo "FRIGATE_${N}_USER=${!u:-${CAM_USER:-admin}}"
    echo "FRIGATE_${N}_PASS=${!p:-$CAM_PASS}"   # raw: Frigate URL-encodes it itself (pre-encoding gives 401)
    echo "FRIGATE_${N}_HOST=${!ho:-$h}"
  done; } > "$ENVF"
sudo docker rm -f frigate >/dev/null 2>&1 || true
sudo docker run -d --name frigate --restart unless-stopped --network host --shm-size 256m \
  --env-file "$ENVF" -v "$D/config:/config" -v "$D/media:/media/frigate" \
  --tmpfs /tmp/cache:size=500000000 ghcr.io/blakeblackshear/frigate:stable
