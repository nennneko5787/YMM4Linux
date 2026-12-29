#!/usr/bin/env bash
# Install the Linux-host FFmpeg bridge shim into an existing YMM4 installation's
# user resources folder (YMM4's documented user-FFmpeg override location).
# The YMM4 application files themselves are not modified.
# Usage: scripts/install-ffmpeg-shim.sh [YMM4_DIR]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="${1:-${YMM4_DIR:-$ROOT/YMM4-official}}"
APP_DIR="$(cd "$APP_DIR" && pwd)"
BUNDLED="$APP_DIR/Resources/bin/x64/ffmpeg"
TARGET="$APP_DIR/user/resources/ffmpeg"
SHIM="$ROOT/runtime/ffmpeg-shim/ffmpeg.exe"

if [ ! -d "$BUNDLED" ] || [ ! -f "$BUNDLED/ffmpeg.exe" ]; then
  echo "Bundled ffmpeg folder not found: $BUNDLED" >&2
  exit 2
fi
if [ ! -f "$SHIM" ]; then
  echo "FFmpeg shim not found: $SHIM" >&2
  exit 2
fi
if [ ! -w "$APP_DIR" ]; then
  echo "YMM4 directory is not writable (portable user directory unavailable): $APP_DIR" >&2
  exit 2
fi

mkdir -p "$TARGET"
# Copy the matching managed FFmpeg DLLs (used by FFmpeg.AutoGen in-process).
for dll in "$BUNDLED"/*.dll; do
  [ -e "$dll" ] || continue
  base="$(basename "$dll")"
  if ! cmp -s "$dll" "$TARGET/$base" 2>/dev/null; then
    cp -f "$dll" "$TARGET/$base"
  fi
done
if [ -f "$BUNDLED/ffprobe.exe" ] && ! cmp -s "$BUNDLED/ffprobe.exe" "$TARGET/ffprobe.exe" 2>/dev/null; then
  cp -f "$BUNDLED/ffprobe.exe" "$TARGET/ffprobe.exe"
fi
if ! cmp -s "$SHIM" "$TARGET/ffmpeg.exe" 2>/dev/null; then
  cp -f "$SHIM" "$TARGET/ffmpeg.exe"
fi
chmod 0644 "$TARGET/ffmpeg.exe"
