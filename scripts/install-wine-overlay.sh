#!/usr/bin/env bash
# Install a prebuilt patched Wine DLL overlay archive into the Wine runtime.
# Usage: scripts/install-wine-overlay.sh [--wine-dir DIR] ARCHIVE
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

WINE_DIR="${YMM4_WINE_DIR:-$ROOT/runtime/wine-d2d1}"
ARCHIVE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --wine-dir)
      [ $# -ge 2 ] || die "--wine-dir requires a directory"
      WINE_DIR="$2"
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--wine-dir DIR] ARCHIVE"
      exit 0
      ;;
    *)
      [ -z "$ARCHIVE" ] || die "unexpected argument: $1"
      ARCHIVE="$1"
      ;;
  esac
  shift
done
[ -n "$ARCHIVE" ] || die "overlay archive path required"
[ -f "$ARCHIVE" ] || die "overlay archive not found: $ARCHIVE"
[ -x "$WINE_DIR/bin/wine" ] || die "Wine runtime not found: $WINE_DIR (run scripts/bootstrap.sh first)"

# Validate archive entries before extracting.
while IFS= read -r entry; do
  entry="${entry#./}"
  [ -z "$entry" ] && continue
  case "$entry" in
    /*|../*|*/../*|*/..|..)
      die "refusing unsafe path in overlay archive: $entry"
      ;;
    .ymm4-patch-revision|lib/|lib/wine/|lib/wine/x86_64-windows/|lib/wine/x86_64-unix/)
      ;;
    lib/wine/x86_64-windows/d2d1.dll|lib/wine/x86_64-windows/dwrite.dll|lib/wine/x86_64-windows/wined3d.dll|lib/wine/x86_64-windows/win32u.dll|lib/wine/x86_64-unix/dwrite.so|lib/wine/x86_64-unix/win32u.so)
      ;;
    *)
      die "unexpected file in overlay archive: $entry"
      ;;
  esac
done < <(tar -tJf "$ARCHIVE")

archive_rev="$(tar -xJOf "$ARCHIVE" .ymm4-patch-revision 2>/dev/null | tr -d '[:space:]' || true)"
if [ -n "$archive_rev" ] && [ "$archive_rev" != "$PATCH_REVISION" ]; then
  die "overlay archive is for patch revision $archive_rev, expected $PATCH_REVISION"
fi

tar -xJf "$ARCHIVE" -C "$WINE_DIR"
for f in \
  lib/wine/x86_64-windows/d2d1.dll \
  lib/wine/x86_64-windows/dwrite.dll \
  lib/wine/x86_64-windows/wined3d.dll \
  lib/wine/x86_64-windows/win32u.dll \
  lib/wine/x86_64-unix/dwrite.so \
  lib/wine/x86_64-unix/win32u.so
do
  [ -s "$WINE_DIR/$f" ] || die "overlay archive did not provide $f"
done
chmod 0755 "$WINE_DIR/lib/wine/x86_64-unix/dwrite.so"
chmod 0755 "$WINE_DIR/lib/wine/x86_64-unix/win32u.so"
ymm4_mark_wine_patched "$WINE_DIR"
log "installed patched Wine overlay into $WINE_DIR"
