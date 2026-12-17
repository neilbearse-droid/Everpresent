#!/usr/bin/env bash
# Point Shell at your real Dojo.
#
#   shell/scripts/setup-dojo.sh "/path/to/your/Dojo folder"
#
# It never touches that folder. It makes a read-only COPY of the Markdown
# exports in ~/ShellService/dojo/real (Shell only ever reads the copy), adds a
# "real" workspace to ~/ShellService/config.toml (backed up first) and makes it
# the default. Run it again after you change the originals to refresh the copy.
# Undo: set default_workspace = "synthetic" in config.toml.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
config="${SHELL_CONFIG:-$HOME/ShellService/config.toml}"
dest="$HOME/ShellService/dojo/real"
py="$here/service/.venv/bin/python"

src="${1:-}"
if [ -z "$src" ] || [ ! -d "$src" ]; then
  echo "Give the folder that holds SPLINTER.md, in quotes:" >&2
  echo "  $0 \"/path/to/Dojo\"" >&2
  echo "Not sure where it is? Try: mdfind -name SPLINTER.md" >&2
  exit 1
fi
src="$(cd "$src" && pwd)"
[ -f "$config" ] || { echo "No $config yet. Run shell/scripts/setup-voice.sh first." >&2; exit 1; }
[ -x "$py" ] || { echo "Run shell/scripts/run-service.sh once first (it sets up Python)." >&2; exit 1; }
[ -f "$src/SPLINTER.md" ] || { echo "No SPLINTER.md in $src. Is that the right folder?" >&2; exit 1; }
case "$dest" in "$src"|"$src"/*) echo "The copy can't live inside the source folder." >&2; exit 1;; esac

echo "== 1/3 copy (your originals are not changed)"
if [ -d "$dest" ]; then chmod -R u+w "$dest"; rm -rf "$dest"; fi
mkdir -p "$dest"
n=0
for f in "$src"/*.md; do
  [ -f "$f" ] || continue
  cp "$f" "$dest/"; n=$((n + 1))
done
for extra in roster.json vocabulary.txt Vocabulary.txt; do
  [ -f "$src/$extra" ] && cp "$src/$extra" "$dest/"
done
if [ -f "$dest/Vocabulary.txt" ] && [ ! -f "$dest/vocabulary.txt" ]; then mv "$dest/Vocabulary.txt" "$dest/vocabulary.txt"; fi
if [ ! -f "$dest/roster.json" ]; then
  # Your folder has no roster: use the standard one (Splinter, the four turtles,
  # Karai, Slash; Metalhead and the Ancient One stay out of chat). An agent whose
  # file isn't there shows as unavailable; nothing is made up.
  "$py" - "$here/fixtures/dojo/roster.json" "$dest/roster.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
r["_comment"] = "Standard Dojo roster, copied by setup-dojo.sh. Edit it here to add aliases or lanes."
json.dump(r, open(sys.argv[2], "w"), indent=1)
PY
fi
echo "Copied $n Markdown files to $dest"

echo "== 2/3 check"
"$py" - "$here/service" "$dest" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from shell_service.dojo import load_dojo
d = load_dojo("real", Path(sys.argv[2]), False)
if d.missing_root:
    print("  Missing for everyone:", ", ".join(d.missing_root))
if d.conflicts:
    print("  Duplicate copies (rename or remove one):", ", ".join(d.conflicts))
notes = [f for f in ("NOW.md", *d.shared_files) if f in d.manifest]
print("  Notes for every agent:", ", ".join(notes) if notes else "none (add a NOW.md with what's live, then run this again)")
for a in d.agents.values():
    if a.patrol:
        continue
    state = "ok" if a.available else "unavailable, missing " + ", ".join(a.missing)
    print(f"  {a.display_name:<14} {state}")
PY
chmod -R a-w "$dest"

echo "== 3/3 config"
cp "$config" "$config.bak-$(date +%Y%m%d-%H%M%S)"
"$py" - "$config" "$dest" <<'PY'
import re, sys
from pathlib import Path

path, dest = Path(sys.argv[1]), sys.argv[2]
text = path.read_text(encoding="utf-8")
vocab = Path(dest, "vocabulary.txt")
if "[workspaces.real]" not in text:
    block = f'\n[workspaces.real]\ndisplay_name = "Dojo"\ndojo_dir = "{dest}"\n'
    if vocab.exists():
        block += f'vocabulary_file = "{vocab}"\n'
    block += "demo = false\n"
    # Workspaces go before [transcriber] so the file stays tidy; else at the end.
    m = re.search(r"^\[transcriber\]", text, re.M)
    text = text[: m.start()] + block.lstrip("\n") + "\n" + text[m.start():] if m else text + block
# default_workspace = "real" inside [service] only.
out, in_svc, done = [], False, False
for line in text.splitlines(keepends=True):
    s = line.strip()
    if s.startswith("["):
        if in_svc and not done:
            out.append('default_workspace = "real"\n')
            done = True
        in_svc = s == "[service]"
    elif in_svc and re.match(r"default_workspace\s*=", s):
        line, done = 'default_workspace = "real"\n', True
    out.append(line)
path.write_text("".join(out), encoding="utf-8")
PY
"$py" -c "import sys; sys.path.insert(0, '$here/service'); from pathlib import Path; from shell_service.config import load_settings; s = load_settings(Path('$config')); print('Default workspace:', s.default_workspace, '->', s.workspaces[s.default_workspace].dojo_dir)"
echo
echo "Done. Restart the service to use it:"
echo "  pkill -f \"shell_service.*serve\"; sleep 2; shell/scripts/run-service.sh"
