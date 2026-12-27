#!/usr/bin/env bash
# Builds the low-spec Windows installer on Linux (or in GitHub Actions):
#   installer/build.sh [version]   ->  installer/build/Karaoke-LowSpec-Setup-<version>.exe
# Needs curl, unzip, python3 and makensis (apt install nsis). Downloads Godot,
# its Windows export template, uv, Deno and FFmpeg into installer/build/cache.
set -euo pipefail

VERSION="${1:-0.1.0}"
GODOT_VERSION="4.7.2"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
BUILD="$HERE/build"
CACHE="$BUILD/cache"
STAGE="$BUILD/stage"
OUT="$BUILD/Karaoke-LowSpec-Setup-$VERSION.exe"
GH="https://github.com"
mkdir -p "$CACHE"

fetch() {  # url file
  [ -s "$CACHE/$2" ] || curl -fsSL --retry 3 -o "$CACHE/$2" "$1"
}
fetch "$GH/godotengine/godot/releases/download/$GODOT_VERSION-stable/Godot_v$GODOT_VERSION-stable_linux.x86_64.zip" godot.zip
fetch "$GH/godotengine/godot/releases/download/$GODOT_VERSION-stable/Godot_v$GODOT_VERSION-stable_export_templates.tpz" templates.tpz
fetch "$GH/astral-sh/uv/releases/latest/download/uv-x86_64-pc-windows-msvc.zip" uv.zip
fetch "$GH/denoland/deno/releases/latest/download/deno-x86_64-pc-windows-msvc.zip" deno.zip
# Always the newest: YouTube breaks old versions (the game updates it daily too).
rm -f "$CACHE/yt-dlp.exe"
fetch "$GH/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe" yt-dlp.exe
# BtbN's GPL build has libtheora and libvorbis, which the importer encodes with.
fetch "$GH/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip" ffmpeg.zip

# Godot and its Windows release template (only that one file is unpacked).
GODOT="$CACHE/godot"
[ -x "$GODOT" ] || { unzip -q -o -d "$CACHE" "$CACHE/godot.zip"; mv "$CACHE/Godot_v$GODOT_VERSION-stable_linux.x86_64" "$GODOT"; }
TPL="${XDG_DATA_HOME:-$HOME/.local/share}/godot/export_templates/$GODOT_VERSION.stable"
if [ ! -s "$TPL/windows_release_x86_64.exe" ]; then
  mkdir -p "$TPL"
  unzip -q -o -j -d "$TPL" "$CACHE/templates.tpz" templates/windows_release_x86_64.exe templates/version.txt
fi

rm -rf "$STAGE"
mkdir -p "$STAGE/tools" "$STAGE/generator"

# The game, with the pack embedded in the .exe.
cp "$HERE/windows_export_presets.cfg" "$REPO/game/export_presets.cfg"
trap 'rm -f "$REPO/game/export_presets.cfg"' EXIT
"$GODOT" --headless --path "$REPO/game" --import >/dev/null 2>&1 || true
"$GODOT" --headless --path "$REPO/game" --export-release "Windows Desktop" "$STAGE/Karaoke.exe"
[ -s "$STAGE/Karaoke.exe" ] || { echo "Godot export failed" >&2; exit 1; }

# The song importer's source; setup.cmd installs its packages on the PC.
cp -r "$REPO/generator/src" "$REPO/generator/pyproject.toml" "$REPO/generator/uv.lock" \
  "$REPO/generator/README.md" "$STAGE/generator/"
find "$STAGE/generator" -name __pycache__ -prune -exec rm -rf {} +
cp "$REPO/LICENSE" "$STAGE/LICENSE.txt"
cp "$HERE/install.cfg" "$HERE/setup.cmd" "$STAGE/"
printf '\n[app]\nversion="%s"\n' "$VERSION" >> "$STAGE/install.cfg"
sed -i 's/$/\r/' "$STAGE/setup.cmd" "$STAGE/install.cfg"

unzip -q -o -j -d "$STAGE/tools" "$CACHE/uv.zip" uv.exe
cp "$CACHE/yt-dlp.exe" "$STAGE/tools/"
unzip -q -o -j -d "$STAGE/tools" "$CACHE/deno.zip" deno.exe
unzip -q -o -j -d "$STAGE/tools" "$CACHE/ffmpeg.zip" '*/bin/ffmpeg.exe' '*/bin/ffprobe.exe'

makensis -V2 -DVERSION="$VERSION" -DSTAGE="$STAGE" -DOUTFILE="$OUT" "$HERE/karaoke.nsi"
ls -l "$OUT"
