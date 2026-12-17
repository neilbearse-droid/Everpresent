#!/usr/bin/env bash
# Let your agents look things up in your real tools: Shell hands each question
# to Claude Code on this Mac, signed in with your claude.ai account, so your
# claude.ai connectors (Asana, Gmail, Drive, ...) come with it.
#
# Read-only for now: lookups are allowed; anything that sends, edits, deletes,
# moves or runs is blocked (shell_service/hooks/readonly.py).
#
#   shell/scripts/setup-agents.sh        check Claude Code, switch Shell to it
# Undo: set [llm] provider back to "anthropic" (or "mock") in config.toml.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
config="${SHELL_CONFIG:-$HOME/ShellService/config.toml}"
py="$here/service/.venv/bin/python"

[ -f "$config" ] || { echo "No $config yet. Run shell/scripts/setup-voice.sh first." >&2; exit 1; }
[ -x "$py" ] || { echo "Run shell/scripts/run-service.sh once first (it sets up Python)." >&2; exit 1; }

echo "== 1/3 Claude Code"
claude=""
for c in "$(command -v claude || true)" "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
  [ -n "$c" ] && [ -x "$c" ] && { claude="$c"; break; }
done
if [ -z "$claude" ]; then
  echo "Claude Code isn't installed. Install it, sign in, then run this again:" >&2
  echo "  brew install --cask claude-code     (or: curl -fsSL https://claude.ai/install.sh | bash)" >&2
  exit 1
fi
echo "OK: $claude ($("$claude" --version 2>/dev/null | head -1))"

echo "== 2/3 sign-in (your claude.ai account brings your connectors)"
status="$(env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_OAUTH_TOKEN "$claude" auth status --text 2>&1 || true)"
echo "$status" | sed 's/^/  /'
if echo "$status" | grep -qi "not logged in\|not signed in\|no auth"; then
  echo "Sign in first: run '$claude', choose your Claude account (not an API key), then run this again." >&2
  exit 1
fi
echo "Connectors Claude Code can see:"
env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_OAUTH_TOKEN "$claude" mcp list 2>&1 | sed 's/^/  /' | head -30

echo "== 3/3 switch Shell to Claude Code"
cp "$config" "$config.bak-$(date +%Y%m%d-%H%M%S)"
"$py" - "$config" "$claude" <<'PY'
import re, sys
from pathlib import Path

path, claude = Path(sys.argv[1]), sys.argv[2]
out, in_llm, seen, done_p, done_b = [], False, False, False, False
lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
for line in lines:
    s = line.strip()
    if s.startswith("["):
        if in_llm:
            if not done_p:
                out.append('provider = "claude_code"\n'); done_p = True
            if not done_b:
                out.append(f'claude_bin = "{claude}"\n'); done_b = True
        in_llm = s == "[llm]"
        seen = seen or in_llm
    elif in_llm and re.match(r"provider\s*=", s):
        line, done_p = 'provider = "claude_code"\n', True
    elif in_llm and re.match(r"claude_bin\s*=", s):
        line, done_b = f'claude_bin = "{claude}"\n', True
    out.append(line)
if in_llm:
    if not done_p:
        out.append('provider = "claude_code"\n')
    if not done_b:
        out.append(f'claude_bin = "{claude}"\n')
if not seen:
    out.append(f'\n[llm]\nprovider = "claude_code"\nclaude_bin = "{claude}"\n')
path.write_text("".join(out), encoding="utf-8")
PY
"$py" -c "import sys; sys.path.insert(0, '$here/service'); from pathlib import Path; from shell_service.config import load_settings; s = load_settings(Path('$config')); print('Answers now come from:', s.llm.provider, '(' + s.llm.claude_bin + ')')"
echo
echo "Restart the service to use it:"
echo "  pkill -f \"shell_service.*serve\"; sleep 2; shell/scripts/run-service.sh"
echo "(or, with autostart on: launchctl kickstart -k gui/\$(id -u)/com.shell.service)"
