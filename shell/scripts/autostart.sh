#!/usr/bin/env bash
# Start Shell by itself when you log in, and restart it if it stops.
#
#   shell/scripts/autostart.sh on       install and start both
#   shell/scripts/autostart.sh off      stop both and remove them
#   shell/scripts/autostart.sh status   is each one running?
#   shell/scripts/autostart.sh logs     the last lines of each log
#
# Two macOS LaunchAgents (per user, no admin rights): the Shell service
# (run-service.sh) and the charm bridge (charm.sh run). The bridge waits
# quietly until the charm is plugged in. Logs go to ~/ShellService/logs.
# After 'on', close the Terminal windows you used to run them by hand.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
agents="$HOME/Library/LaunchAgents"
logs="$HOME/ShellService/logs"
uid="$(id -u)"
labels=(com.shell.service com.shell.charm)

script_for() {
  case "$1" in
    com.shell.service) echo "$here/scripts/run-service.sh" ;;
    com.shell.charm) echo "$here/scripts/charm.sh run" ;;
  esac
}

plist() {
  local label="$1" cmd
  cmd="$(script_for "$label")"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>-c</string><string>exec $cmd</string></array>
  <key>WorkingDirectory</key><string>$here/..</string>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string><key>PYTHONUNBUFFERED</key><string>1</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$logs/${label#com.shell.}.log</string>
  <key>StandardErrorPath</key><string>$logs/${label#com.shell.}.log</string>
</dict>
</plist>
EOF
}

running() { launchctl print "gui/$uid/$1" 2>/dev/null | grep -q "state = running"; }

case "${1:-}" in
  on)
    [ "$(uname)" = Darwin ] || { echo "This is for macOS." >&2; exit 1; }
    [ -f "$HOME/ShellService/config.toml" ] || { echo "Run shell/scripts/setup-voice.sh first." >&2; exit 1; }
    # A copy started by hand would hold the port and the USB cable.
    pkill -f "shell_service.*serve" 2>/dev/null || true
    pkill -f "shell_charm run" 2>/dev/null || true
    sleep 2
    mkdir -p "$agents" "$logs"
    for l in "${labels[@]}"; do
      launchctl bootout "gui/$uid/$l" 2>/dev/null || true
      plist "$l" >"$agents/$l.plist"
      launchctl bootstrap "gui/$uid" "$agents/$l.plist"
    done
    for _ in $(seq 1 30); do
      curl -fsS http://127.0.0.1:8443/v1/health >/dev/null 2>&1 && break
      sleep 1
    done
    "$0" status
    echo "Shell now starts when you log in. You can close the other Terminal windows."
    echo "If macOS asks whether 'security' may use your Keychain (for the Claude key), click Always Allow."
    ;;
  off)
    for l in "${labels[@]}"; do
      launchctl bootout "gui/$uid/$l" 2>/dev/null || true
      rm -f "$agents/$l.plist"
    done
    echo "Stopped. Shell no longer starts by itself. Start it by hand with run-service.sh and charm.sh run."
    ;;
  status)
    for l in "${labels[@]}"; do
      if running "$l"; then s="running"; elif [ -f "$agents/$l.plist" ]; then s="installed, not running (see: $0 logs)"; else s="off"; fi
      printf '%-8s %s\n' "${l#com.shell.}" "$s"
    done
    if curl -fsS http://127.0.0.1:8443/v1/health >/dev/null 2>&1; then echo "health   ok"; else echo "health   service not answering"; fi
    ;;
  logs)
    for l in service charm; do
      echo "== $l ($logs/$l.log)"
      tail -n 15 "$logs/$l.log" 2>/dev/null || echo "(no log yet)"
    done
    ;;
  *)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
