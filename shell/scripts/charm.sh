#!/usr/bin/env bash
# The USB charm, from the Mac it is plugged into.
#
#   charm.sh ports              list charm USB ports
#   charm.sh backup             copy the board's whole 16 MB flash to ~/ShellService/charm-backups/
#   charm.sh flash              write the Shell firmware (refuses unless a backup exists)
#   charm.sh restore FILE       write a backup (or Waveshare's factory .bin) back to the board
#   charm.sh pair URL CODE      pair the bridge with the Shell service
#   charm.sh run                run the bridge (talks to the charm over USB)
#
# Set CHARM_PORT to pick a port when more than one board is plugged in.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
charm="$here/charm"
dist="$charm/firmware/dist"
backups="$HOME/ShellService/charm-backups"

venv() {
  if [ ! -x "$charm/.venv/bin/python" ]; then
    py="$(command -v python3.12 || command -v python3)"
    "$py" -m venv "$charm/.venv"
    "$charm/.venv/bin/pip" install -q -r "$charm/requirements.lock"
  fi
}

port() {
  if [ -n "${CHARM_PORT:-}" ]; then echo "$CHARM_PORT"; return; fi
  # shellcheck disable=SC2012
  found=$(ls /dev/cu.usbmodem* /dev/ttyACM* 2>/dev/null || true)
  count=$(printf '%s' "$found" | grep -c . || true)
  if [ "$count" -eq 0 ]; then echo "No charm found. Check the USB-C cable." >&2; exit 1; fi
  if [ "$count" -gt 1 ]; then
    echo "More than one port. Pick one with CHARM_PORT=...:" >&2; echo "$found" >&2; exit 1
  fi
  echo "$found"
}

esptool() {
  "$charm/.venv/bin/esptool" --chip esp32s3 --port "$(port)" --baud 921600 \
    --before default-reset --after hard-reset "$@"
}

check_dist() {
  (cd "$dist" && shasum -a 256 -c SHA256SUMS >/dev/null) \
    || { echo "Firmware files don't match SHA256SUMS. Not flashing." >&2; exit 1; }
}

cmd="${1:-}"; shift || true
case "$cmd" in
  ports)
    ls /dev/cu.usbmodem* /dev/ttyACM* 2>/dev/null || echo "No charm found."
    ;;
  backup)
    venv
    mkdir -p "$backups"; chmod 700 "$HOME/ShellService" "$backups" 2>/dev/null || true
    out="$backups/charm-$(date +%Y%m%d-%H%M%S).bin"
    echo "Reading the whole flash (16 MB, about 3 minutes)..."
    esptool read-flash 0 0x1000000 "$out"
    size=$(wc -c < "$out" | tr -d ' ')
    if [ "$size" -ne 16777216 ]; then echo "Backup is $size bytes, expected 16777216. Don't flash." >&2; exit 1; fi
    (cd "$backups" && shasum -a 256 "$(basename "$out")" > "$(basename "$out").sha256")
    echo "Backup saved: $out"
    ;;
  flash)
    venv; check_dist
    # Only a backup that passed the size check has a .sha256 next to it.
    good=""
    for f in "$backups"/charm-*.bin; do
      if [ -f "$f.sha256" ] && (cd "$backups" && shasum -a 256 -c "$(basename "$f").sha256" >/dev/null 2>&1); then good="$f"; fi
    done
    if [ -z "$good" ]; then
      echo "No complete backup in $backups yet. Run: $0 backup" >&2; exit 1
    fi
    echo "Backup found: $good"
    (cd "$dist" && esptool write-flash -z --flash-mode keep --flash-freq keep --flash-size keep \
      0x0 bootloader.bin 0x8000 partitions.bin 0xe000 boot_app0.bin 0x10000 shell_charm.bin)
    echo "Flashed. The charm restarts by itself."
    ;;
  restore)
    file="${1:?Usage: $0 restore FILE.bin}"
    venv
    [ -f "$file" ] || { echo "No such file: $file" >&2; exit 1; }
    if [ -f "$file.sha256" ]; then (cd "$(dirname "$file")" && shasum -a 256 -c "$(basename "$file").sha256" >/dev/null) || { echo "Checksum mismatch: $file" >&2; exit 1; }; fi
    esptool write-flash -z 0x0 "$file"
    echo "Restored $file."
    ;;
  pair)
    venv
    url="${1:?Usage: $0 pair URL CODE}"; code="${2:?Usage: $0 pair URL CODE}"
    cd "$charm" && exec .venv/bin/python -m shell_charm pair --service "$url" --code "$code"
    ;;
  run)
    venv
    cd "$charm" && exec .venv/bin/python -m shell_charm run ${CHARM_PORT:+--port "$CHARM_PORT"}
    ;;
  *)
    sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1
    ;;
esac
