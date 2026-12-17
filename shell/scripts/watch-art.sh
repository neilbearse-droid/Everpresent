#!/usr/bin/env bash
# Copy your private art into the watch app's asset catalog before building.
# Reads ~/ShellService/art (or the folder given): <agent>.png portraits and
# shell.png for the app icon. The copies are git-ignored, so the art stays
# on this Mac. Run again after changing the art, then build in Xcode.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
src="${1:-$HOME/ShellService/art}"
assets="$here/watch/Shell/Resources/Assets.xcassets"
[ -d "$src" ] || { echo "No art folder at $src" >&2; exit 1; }

fit() {  # fit FILE OUT MAXPX: shrink with sips on a Mac, plain copy elsewhere
  if command -v sips >/dev/null 2>&1; then
    sips -s format png -Z "$3" "$1" --out "$2" >/dev/null
  else
    cp "$1" "$2"
  fi
}

count=0
for f in "$src"/*.png; do
  [ -e "$f" ] || continue
  id="$(basename "$f" .png)"
  case "$id" in
    shell)
      fit "$f" "$assets/AppIcon.appiconset/AppIcon.png" 1024
      echo "App icon: $id.png"
      ;;
    shell-wordmark) ;;  # not used on the watch
    *[!a-z0-9_-]*) echo "Skipped $id.png: use a lowercase agent id as the name" ;;
    *)
      set_dir="$assets/Agent-$id.imageset"
      mkdir -p "$set_dir"
      fit "$f" "$set_dir/$id.png" 240
      cat > "$set_dir/Contents.json" <<JSON
{
  "images" : [ { "filename" : "$id.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
      count=$((count + 1))
      ;;
  esac
done
echo "Portraits: $count. Now build the Shell scheme in Xcode."
