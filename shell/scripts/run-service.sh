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
exec .venv/bin/python -m shell_service "$@" serve
