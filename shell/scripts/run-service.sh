#!/usr/bin/env bash
# Start the Mac service. Uses $SHELL_CONFIG or ~/ShellService/config.toml.
# With --demo and no config: fixtures + mock on http://127.0.0.1:8443 (simulator only).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here/service"
if [ ! -x .venv/bin/python ]; then
  python3 -m venv .venv
  .venv/bin/pip install -q -r requirements.lock
fi
# Something already on the port (usually a demo left running) stops the
# service after it loads Whisper; say so up front instead.
if curl -fsS --max-time 2 http://127.0.0.1:8443/v1/health >/dev/null 2>&1; then
  echo "A Shell service is already running on port 8443 (often in another Terminal window)." >&2
  echo "Press Ctrl-C in that window, or stop it with: pkill -f \"shell_service.*serve\"" >&2
  echo "Then run this again. (A config change only takes effect after a restart.)" >&2
  exit 1
fi
# A Claude API key saved by setup-claude.sh lives in the macOS Keychain, not in
# a file; hand it to this process only. An existing ANTHROPIC_API_KEY wins.
if [ -z "${ANTHROPIC_API_KEY:-}" ] && command -v security >/dev/null 2>&1; then
  if key="$(security find-generic-password -s shell-anthropic -a "$USER" -w 2>/dev/null)"; then
    export ANTHROPIC_API_KEY="$key"
  fi
fi
exec .venv/bin/python -m shell_service "$@" serve
