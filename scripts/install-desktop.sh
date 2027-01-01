#!/usr/bin/env bash
# Install a .desktop launcher for YMM4Linux.
# Usage: install-desktop.sh [--desktop] [--uninstall]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

INSTALL_DESKTOP=0
UNINSTALL=0

usage() {
  cat <<EOF
Usage: $0 [options]

Options:
  --desktop     Also create a launcher on the desktop
  --uninstall   Remove installed launchers
  -h, --help    Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --desktop) INSTALL_DESKTOP=1 ;;
    --uninstall) UNINSTALL=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

APP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
APP_DESKTOP="$APP_DIR/ymm4.desktop"

desktop_dir() {
  local dir=""
  if command -v xdg-user-dir >/dev/null 2>&1; then
    dir="$(xdg-user-dir DESKTOP 2>/dev/null || true)"
  fi
  if [ -z "$dir" ] || [ "$dir" = "$HOME" ]; then
    dir="${XDG_DESKTOP_DIR:-$HOME/Desktop}"
  fi
  printf '%s\n' "$dir"
}
DESKTOP_DIR="$(desktop_dir)"
DESKTOP_FILE="$DESKTOP_DIR/ymm4.desktop"

if [ "$UNINSTALL" = 1 ]; then
  rm -f "$APP_DESKTOP" "$DESKTOP_FILE"
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
  fi
  log "removed desktop launchers"
  exit 0
fi

[ -x "$ROOT/ymm4" ] || die "launcher script not found: $ROOT/ymm4"

# Quote paths for the Exec key per the Desktop Entry Specification.
exec_quote() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//\`/\\\`}"
  s="${s//\$/\\\$}"
  s="${s//%/%%}"
  printf '%s' "$s"
}
EXEC_PATH="$(exec_quote "$ROOT/ymm4")"

ICON="$ROOT/YMM4-official/Resources/YMM_logo.png"
[ -f "$ICON" ] || ICON="applications-multimedia"

write_entry() {
  local dest="$1"
  mkdir -p "$(dirname "$dest")"
  cat > "$dest" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=YukkuriMovieMaker 4
Name[ja]=ゆっくりMovieMaker4
GenericName=Video Editor
GenericName[ja]=動画編集ソフト
Comment=YukkuriMovieMaker 4 on Linux (Wine)
Comment[ja]=Linux 上の Wine でゆっくりMovieMaker4 を起動
Exec="$EXEC_PATH" %f
TryExec=$ROOT/ymm4
Path=$ROOT
Icon=$ICON
Terminal=false
StartupNotify=false
Categories=AudioVideo;Video;AudioVideoEditing;
Keywords=YMM4;Yukkuri;Movie;Video;Editor;動画編集;ゆっくり;
EOF
  chmod 644 "$dest"
}

write_entry "$APP_DESKTOP"
if command -v desktop-file-validate >/dev/null 2>&1; then
  desktop-file-validate "$APP_DESKTOP"
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
fi
log "installed application launcher: $APP_DESKTOP"

if [ "$INSTALL_DESKTOP" = 1 ]; then
  mkdir -p "$DESKTOP_DIR"
  write_entry "$DESKTOP_FILE"
  chmod 755 "$DESKTOP_FILE"
  if command -v gio >/dev/null 2>&1; then
    gio set "$DESKTOP_FILE" metadata::trusted true >/dev/null 2>&1 || true
  fi
  log "installed desktop launcher: $DESKTOP_FILE"
fi
