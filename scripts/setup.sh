#!/usr/bin/env bash
# Prepare a dedicated Wine prefix for YMM4 on Linux.
# No YMM4 files or code are modified; only the Wine runtime and prefix are configured.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WINE_DIR="${YMM4_WINE_DIR:-$ROOT/runtime/wine-d2d1}"
WINE="$WINE_DIR/bin/wine"
WINESERVER="$WINE_DIR/bin/wineserver"
PREFIX="${YMM4_PREFIX:-$ROOT/prefix}"
PATCHED_D2D1="$WINE_DIR/lib/wine/x86_64-windows/d2d1.dll"
PATCHED_DWRITE="$WINE_DIR/lib/wine/x86_64-windows/dwrite.dll"
PATCHED_WINED3D="$WINE_DIR/lib/wine/x86_64-windows/wined3d.dll"
PATCHED_WIN32U="$WINE_DIR/lib/wine/x86_64-windows/win32u.dll"

if [ ! -x "$WINE" ] || [ ! -x "$WINESERVER" ]; then
  echo "Wine runtime not found: $WINE_DIR" >&2
  echo "Run scripts/bootstrap.sh (or ./setup) first." >&2
  exit 2
fi
if [ ! -f "$PATCHED_D2D1" ]; then
  echo "Patched d2d1.dll not found: $PATCHED_D2D1" >&2
  exit 2
fi
if [ ! -f "$PATCHED_DWRITE" ]; then
  echo "Patched dwrite.dll not found: $PATCHED_DWRITE" >&2
  exit 2
fi
if [ ! -f "$PATCHED_WINED3D" ]; then
  echo "Patched wined3d.dll not found: $PATCHED_WINED3D" >&2
  exit 2
fi
if [ ! -f "$PATCHED_WIN32U" ]; then
  echo "Patched win32u.dll not found: $PATCHED_WIN32U" >&2
  exit 2
fi

# Reuse the Linux-installed fonts through fontconfig/Wine's External Fonts.
# Map Windows font families that YMM4 projects expect to an installed
# Japanese font (override with YMM4_FONT_FAMILY=...).
FONT_FAMILY="${YMM4_FONT_FAMILY:-}"
if [ -z "$FONT_FAMILY" ] && command -v fc-match >/dev/null 2>&1; then
  FONT_FAMILY="$(fc-match -f '%{family[0]}' ':lang=ja' 2>/dev/null | head -n 1 || true)"
fi
FONT_FAMILY="${FONT_FAMILY:-Noto Sans CJK JP}"

stop_wine() {
  env WINEPREFIX="$PREFIX" WINEDEBUG=-all "$WINESERVER" -k >/dev/null 2>&1 || true
  env WINEPREFIX="$PREFIX" WINEDEBUG=-all "$WINESERVER" -w >/dev/null 2>&1 || true
}

mkdir -p "$PREFIX"

if [ ! -f "$PREFIX/system.reg" ]; then
  echo "[setup] initializing Wine prefix: $PREFIX"
  # mscoree/mshtml are disabled only during wineboot so the missing
  # wine-mono installer prompt cannot block initialization. At runtime
  # mscoree must stay enabled for .NET Core's IL-only assemblies.
  env WINEPREFIX="$PREFIX" WINEDEBUG=-all \
      WINEDLLOVERRIDES='mscoree,mshtml=d;winedbg.exe=d' \
      timeout 180 "$WINE" wineboot --init >/dev/null 2>&1 || true
  stop_wine
fi

if [ ! -f "$PREFIX/system.reg" ]; then
  echo "Failed to initialize Wine prefix: $PREFIX" >&2
  exit 1
fi

mkdir -p "$PREFIX/drive_c/windows/Fonts" "$PREFIX/drive_c/windows/system32"

# Keep the patched Direct2D and DirectWrite DLLs installed in the prefix too:
# Wine loads the builtin from C:\windows\system32 once the prefix exists.
if ! cmp -s "$PATCHED_D2D1" "$PREFIX/drive_c/windows/system32/d2d1.dll" 2>/dev/null; then
  cp -f "$PATCHED_D2D1" "$PREFIX/drive_c/windows/system32/d2d1.dll"
fi
if ! cmp -s "$PATCHED_DWRITE" "$PREFIX/drive_c/windows/system32/dwrite.dll" 2>/dev/null; then
  cp -f "$PATCHED_DWRITE" "$PREFIX/drive_c/windows/system32/dwrite.dll"
fi
if ! cmp -s "$PATCHED_WINED3D" "$PREFIX/drive_c/windows/system32/wined3d.dll" 2>/dev/null; then
  cp -f "$PATCHED_WINED3D" "$PREFIX/drive_c/windows/system32/wined3d.dll"
fi
if ! cmp -s "$PATCHED_WIN32U" "$PREFIX/drive_c/windows/system32/win32u.dll" 2>/dev/null; then
  cp -f "$PATCHED_WIN32U" "$PREFIX/drive_c/windows/system32/win32u.dll"
fi

# Older setups copied a bundled Noto Sans CJK JP OTF into the prefix. Fonts now
# come from Linux (fontconfig), so remove that private copy if it is still there.
rm -f "$PREFIX/drive_c/windows/Fonts/NotoSansCJKjp-Regular.otf"

reg_add() {
  env WINEPREFIX="$PREFIX" WINEDEBUG=-all \
      WINEDLLOVERRIDES='winedbg.exe=d' \
      "$WINE" reg add "$@" >/dev/null 2>&1 || true
}

reg_delete() {
  env WINEPREFIX="$PREFIX" WINEDEBUG=-all \
      WINEDLLOVERRIDES='winedbg.exe=d' \
      "$WINE" reg delete "$@" >/dev/null 2>&1 || true
}

# WPF hardware rendering (Direct3D9 through wined3d).  The wined3d patch keeps
# WS_CLIPCHILDREN top-level windows on the GDI present path, so the child
# WinFormsHost preview stays visible over the hardware-rendered parent window.
reg_add 'HKCU\Software\Microsoft\Avalon.Graphics' /v DisableHWAcceleration \
  /t REG_DWORD /d 0 /f

# Remove the old private font registration, if present.
reg_delete 'HKLM\Software\Microsoft\Windows NT\CurrentVersion\Fonts' \
  /v 'Noto Sans CJK JP Regular (OpenType)' /f

# Japanese Windows font fallbacks -> installed Japanese Linux font.
for family in \
  'Segoe UI' 'Segoe UI Symbol' 'Ebrima' 'Microsoft Sans Serif' \
  'Lucida Sans Unicode' 'Yu Gothic UI' 'Yu Gothic' 'Meiryo UI' 'Meiryo' \
  'MS UI Gothic' 'MS Gothic' 'Microsoft YaHei UI' 'Microsoft JhengHei UI' \
  'SimSun' 'MingLiU' 'Malgun Gothic' 'Gulim'
do
  reg_add 'HKCU\Software\Wine\Fonts\Replacements' /v "$family" \
    /t REG_SZ /d "$FONT_FAMILY" /f
done

stop_wine

echo "[setup] ready: $PREFIX"
echo "[setup] Linux fonts (fontconfig) are used directly; Japanese fallback: $FONT_FAMILY"
echo "[setup] launch with: $ROOT/ymm4 [YMM4 directory or .exe] [args...]"
