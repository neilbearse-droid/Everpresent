#!/usr/bin/env bash
# Real transcription with Whisper on this Mac. Claude stays OFF (mock replies):
# turning that on is a separate, deliberate step (docs/claude-api.md).
#
#   setup-voice.sh            checks whisper.cpp, downloads a model, tests it on
#                             a sample clip, writes ~/ShellService/config.toml
#
# Safe to run again. An existing config.toml is never edited: you get the lines
# to change instead.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
home_dir="$HOME/ShellService"
models="$home_dir/models"
model_name="ggml-large-v3-turbo-q5_0.bin"   # about 550 MB; accurate and quick on Apple silicon
model_url="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$model_name"
model="$models/$model_name"
config="$home_dir/config.toml"

step() { printf '\n== %s\n' "$1"; }

step "1/4 whisper.cpp"
prefix="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
cli="$(command -v whisper-cli || echo "$prefix/bin/whisper-cli")"
server="$(command -v whisper-server || echo "$prefix/bin/whisper-server")"
ffmpeg="$(command -v ffmpeg || echo "$prefix/bin/ffmpeg")"
[ -x "$ffmpeg" ] || { echo "ffmpeg is missing. Run: brew install ffmpeg"; exit 1; }
[ -x "$cli" ] || { echo "whisper.cpp is missing. Run: brew install whisper-cpp"; exit 1; }
if [ -x "$server" ]; then
  provider="whisper_server"
  echo "OK: $cli and $server"
else
  provider="whisper_cpp"
  echo "OK: $cli (no whisper-server in this install, so clips load the model each time: slower)"
fi

step "2/4 model"
mkdir -p "$models"
chmod 700 "$home_dir" 2>/dev/null || true
if [ -f "$model" ] && [ "$(wc -c < "$model" | tr -d ' ')" -gt 100000000 ]; then
  echo "OK: $model is already here"
else
  echo "Downloading $model_name (about 550 MB)..."
  curl -fL --progress-bar "$model_url" -o "$model.part"
  size=$(wc -c < "$model.part" | tr -d ' ')
  [ "$size" -gt 100000000 ] || { echo "Download looks wrong ($size bytes). Run this again." >&2; exit 1; }
  mv "$model.part" "$model"
  echo "OK: saved to $model"
fi

step "3/4 test on a sample clip"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"$ffmpeg" -loglevel error -i "$here/fixtures/audio/donnie-cpl.m4a" -ar 16000 -ac 1 -c:a pcm_s16le "$tmp/clip.wav"
start=$(date +%s)
heard="$("$cli" -m "$model" -f "$tmp/clip.wav" -l en -nt -np 2>/dev/null | tr -s ' \n' ' ' | sed 's/^ //')"
echo "Expected: Donnie, give me three checks for a jump in MMA cost per lead."
echo "Heard:    $heard"
echo "Took $(( $(date +%s) - start )) s, including loading the model (the server skips that)."
[ -n "$heard" ] || { echo "Whisper returned nothing. Send me this output." >&2; exit 1; }

step "4/4 config"
lines="[transcriber]
provider = \"$provider\"
whisper_cli = \"$cli\"
whisper_server_bin = \"$server\"
whisper_model = \"$model\""
if [ -f "$config" ]; then
  echo "You already have $config, so I didn't touch it."
  echo "Make its [transcriber] section say:"
  echo
  echo "$lines"
else
  py="$here/service/.venv/bin/python"
  [ -x "$py" ] || py="$(command -v python3.12 || command -v python3)"
  "$py" - "$here" "$config" "$provider" "$cli" "$server" "$model" "$ffmpeg" <<'PY'
import re, sys
from pathlib import Path
here, config, provider, cli, server, model, ffmpeg = sys.argv[1:]
text = (Path(here) / "service" / "config.example.toml").read_text(encoding="utf-8")
text = text.replace("/path/to/Everpresent/shell", here)
text = re.sub(r'^ffmpeg = ".*"', f'ffmpeg = "{ffmpeg}"', text, flags=re.M)
text = re.sub(r'^provider = "fixture".*$', f'provider = "{provider}"', text, flags=re.M)
text = text.replace('# whisper_server_bin = "/opt/homebrew/bin/whisper-server"', f'whisper_server_bin = "{server}"')
text = text.replace('# whisper_cli = "/opt/homebrew/bin/whisper-cli"', f'whisper_cli = "{cli}"')
text = text.replace('# whisper_model = "/Users/YOU/models/ggml-large-v3-turbo.bin"', f'whisper_model = "{model}"')
Path(config).write_text(text, encoding="utf-8")
PY
  chmod 600 "$config"
  echo "Wrote $config: real Whisper, mock Claude, the synthetic demo Dojo."
fi

echo
echo "Next: shell/scripts/run-service.sh   then, in a second window: shell/scripts/desk.sh"
echo "Your words are transcribed for real; replies stay MOCK until you switch Claude on."
