#!/usr/bin/env bash
# Every automated check that runs without Apple hardware:
# service lint + tests, contract drift, and the watch core package tests.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here/service"
if [ ! -x .venv/bin/python ]; then
  python3 -m venv .venv
  .venv/bin/pip install -q -r requirements.lock
fi
.venv/bin/ruff check "$here"
.venv/bin/ruff format --check "$here"
.venv/bin/python -m pytest -q
.venv/bin/pip install -q pyserial==3.5 pillow==13.0.0
.venv/bin/python -m pytest -q "$here/charm/tests"
if command -v swift >/dev/null 2>&1; then
  (cd "$here/watch/ShellCore" && swift test)
else
  echo "swift not found: skipped ShellCore tests"
fi
