#!/usr/bin/env bash
# Switch Shell's answers from MOCK to real Claude. This is the paid step, so it
# asks before each part:
#   1. credentials: an existing sign-in, or an API key kept in the macOS Keychain
#      (never in a file, never in the repo)
#   2. config: llm.provider = "anthropic" in ~/ShellService/config.toml (backed up first)
#   3. one test question through the whole pipeline (about 5 cents at most)
#
# Undo: set llm.provider = "mock" in config.toml. Remove the key with:
#   security delete-generic-password -s shell-anthropic -a "$USER"
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
config="${SHELL_CONFIG:-$HOME/ShellService/config.toml}"
service="$here/service"

step() { printf '\n== %s\n' "$1"; }
ask_yes() { local a; read -r -p "$1 Type yes to go ahead: " a; [ "$a" = "yes" ]; }
keychain_key() { security find-generic-password -s shell-anthropic -a "$USER" -w 2>/dev/null; }

[ -f "$config" ] || { echo "No $config yet. Run shell/scripts/setup-voice.sh first." >&2; exit 1; }
if [ ! -x "$service/.venv/bin/python" ]; then
  py="$(command -v python3.12 || command -v python3)"
  "$py" -m venv "$service/.venv"
  "$service/.venv/bin/pip" install -q -r "$service/requirements.lock"
fi

step "1/3 credentials"
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  echo "OK: ANTHROPIC_API_KEY is set in this Terminal."
elif command -v security >/dev/null 2>&1 && keychain_key >/dev/null; then
  echo "OK: an API key is in your Keychain (shell-anthropic)."
elif command -v ant >/dev/null 2>&1 && ant auth status 2>/dev/null | grep -q "(active)"; then
  echo "OK: you're signed in with 'ant auth login'."
else
  echo "Shell needs access to the Claude API (a Claude Console account, billed separately from claude.ai)."
  echo "  s) sign in with the browser: ant auth login   (recommended, if you have the ant CLI)"
  echo "  k) paste an API key from the Console; it goes into your Keychain, not a file"
  read -r -s -p "Choose s or k (type one letter): " choice
  echo
  choice="$(printf '%s' "$choice" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  case "$choice" in
    sk-*|????????*)
      echo "That looked like a key, typed where s or k goes. It was NOT saved." >&2
      echo "Run this again, type k, then paste the key when it asks." >&2
      exit 1
      ;;
  esac
  case "$choice" in
    s)
      command -v ant >/dev/null 2>&1 || { echo "The ant CLI isn't installed. Install it, or run this again and choose k." >&2; exit 1; }
      ant auth login
      ;;
    k)
      command -v security >/dev/null 2>&1 || { echo "The Keychain needs macOS. Set ANTHROPIC_API_KEY instead." >&2; exit 1; }
      echo "Paste the key when asked (it won't show on screen)."
      security add-generic-password -U -s shell-anthropic -a "$USER" -w
      keychain_key >/dev/null || { echo "The key wasn't saved." >&2; exit 1; }
      echo "Saved to your Keychain as shell-anthropic."
      ;;
    *) echo "Nothing changed."; exit 1 ;;
  esac
fi
if [ -z "${ANTHROPIC_API_KEY:-}" ] && command -v security >/dev/null 2>&1; then
  if key="$(keychain_key)"; then export ANTHROPIC_API_KEY="$key"; fi
fi

step "2/3 switch Claude on"
current="$("$service/.venv/bin/python" - "$config" <<'PY'
import sys, tomllib
print(tomllib.load(open(sys.argv[1], "rb")).get("llm", {}).get("provider", "mock"))
PY
)"
if [ "$current" = "anthropic" ]; then
  echo "OK: Claude is already on in $config."
else
  echo "Answers are MOCK now. Switching on means each Ask is a paid Claude call"
  echo "(capped at [llm] daily_call_limit a day; 100 by default)."
  if ask_yes "Switch Claude on?"; then
    cp "$config" "$config.bak-$(date +%Y%m%d-%H%M%S)"
    "$service/.venv/bin/python" - "$config" <<'PY'
import re, sys
from pathlib import Path

# Set provider = "anthropic" in the [llm] section only ([transcriber] has a
# provider line too). Comments and everything else stay as they are.
path = Path(sys.argv[1])
out, in_llm, seen_llm, done = [], False, False, False
for line in path.read_text(encoding="utf-8").splitlines(keepends=True):
    s = line.strip()
    if s.startswith("["):
        if in_llm and not done:
            out.append('provider = "anthropic"\n')
            done = True
        in_llm = s == "[llm]"
        seen_llm = seen_llm or in_llm
    elif in_llm and not done and re.match(r"provider\s*=", s):
        line = 'provider = "anthropic"\n'
        done = True
    out.append(line)
if in_llm and not done:
    out.append('provider = "anthropic"\n')
if not seen_llm:
    out.append('\n[llm]\nprovider = "anthropic"\n')
path.write_text("".join(out), encoding="utf-8")
PY
    echo "Switched on (backup saved next to it). Restart run-service.sh to use it."
  else
    echo "Left as MOCK."
    exit 0
  fi
fi

step "3/3 one test question"
if ask_yes "Make one test call through the whole pipeline (about 5 cents)?"; then
  (cd "$service" && .venv/bin/python -m shell_service --config "$config" try-claude --yes)
else
  echo "Skipped. Your first real Ask will be the first call."
fi
