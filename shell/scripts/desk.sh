#!/usr/bin/env bash
# Shell Desk: Shell in this Mac's browser, using its microphone.
#
#   desk.sh demo    start a demo service (any recording gets a sample transcript,
#                   replies are MOCK), print a pairing code and open the page.
#                   Ctrl-C stops it.
#   desk.sh         the real service must already be running (run-service.sh):
#                   print a pairing code and open the page.
#
# The page remembers its pairing, so you only need a code the first time.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
url="http://127.0.0.1:8443"

if [ ! -x "$here/service/.venv/bin/python" ]; then
  py="$(command -v python3.12 || command -v python3)"
  "$py" -m venv "$here/service/.venv"
  "$here/service/.venv/bin/pip" install -q -r "$here/service/requirements.lock"
fi
svc() { (cd "$here/service" && .venv/bin/python -m shell_service "$@"); }
up() { curl -fsS "$url/v1/health" >/dev/null 2>&1; }
open_page() {
  if command -v open >/dev/null 2>&1; then open "$url/desk"; else echo "Open $url/desk"; fi
}

if [ "${1:-}" = "demo" ]; then
  if up; then
    echo "A Shell service is already running on port 8443. Stop it first, or run '$0' without 'demo'." >&2
    exit 1
  fi
  mkdir -p "$HOME/ShellService"
  log="$HOME/ShellService/demo-service.log"
  (cd "$here/service" && exec .venv/bin/python -m shell_service --demo --any-audio serve) >"$log" 2>&1 &
  pid=$!
  marker="$HOME/ShellService/.desk-demo"
  echo "$pid" >"$marker"
  trap 'kill $pid 2>/dev/null || true; rm -f "$marker"' EXIT INT TERM
  for _ in $(seq 1 60); do
    up && break
    kill -0 "$pid" 2>/dev/null || { echo "The service stopped. See $log" >&2; exit 1; }
    sleep 0.5
  done
  svc --demo pair | sed -n 's/^Pairing code: /Pairing code (if the page asks): /p'
  open_page
  echo "Demo running: every recording gets the same sample transcript; replies are MOCK."
  echo "Ctrl-C stops it."
  wait "$pid"
else
  up || { echo "Start the service first: shell/scripts/run-service.sh (or use '$0 demo')." >&2; exit 1; }
  mode=()
  # A running demo keeps its own devices: pair against it, not the real setup.
  m="$HOME/ShellService/.desk-demo"
  if [ -f "$m" ] && kill -0 "$(cat "$m")" 2>/dev/null; then mode=(--demo); fi
  svc "${mode[@]}" pair | sed -n 's/^Pairing code: /Pairing code (if the page asks): /p'
  open_page
fi
