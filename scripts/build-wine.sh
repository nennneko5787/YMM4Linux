#!/usr/bin/env bash
# Build the patched Wine DLLs (d2d1, dwrite, wined3d) from the pinned
# giang17/wine source release and install/package them.
#
# Usage:
#   scripts/build-wine.sh [--no-install] [--package] [--output FILE] [--jobs N]
#
# The source archive, llvm-mingw toolchain, and build tree are cached under
# ${YMM4_CACHE_DIR:-${XDG_CACHE_HOME:-~/.cache}/ymm4linux} so repeated builds
# are incremental.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

WINE_DIR="${YMM4_WINE_DIR:-$ROOT/runtime/wine-d2d1}"
JOBS="${YMM4_JOBS:-$(nproc 2>/dev/null || echo 2)}"
DO_INSTALL=1
DO_PACKAGE=0
PACKAGE_OUT="$ROOT/dist/$WINE_OVERLAY_ASSET"

usage() {
  cat <<EOF
Usage: $0 [options]

Options:
  --no-install     Do not copy the built DLLs into runtime/wine-d2d1
  --package        Create $WINE_OVERLAY_ASSET for GitHub Releases
  --output FILE    Package output path (implies --package)
  --jobs N         Parallel make jobs (default: $JOBS)
  -h, --help       Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --no-install)
      DO_INSTALL=0
      ;;
    --package)
      DO_PACKAGE=1
      ;;
    --output)
      [ $# -ge 2 ] || die "--output requires a file path"
      PACKAGE_OUT="$2"
      DO_PACKAGE=1
      shift
      ;;
    --jobs)
      [ $# -ge 2 ] || die "--jobs requires a number"
      JOBS="$2"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown option: $1"
      ;;
  esac
  shift
done

missing=()
for cmd in make flex bison m4 patch tar xz; do
  command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if ! command -v gcc >/dev/null 2>&1 && ! command -v cc >/dev/null 2>&1 && ! command -v clang >/dev/null 2>&1; then
  missing+=("gcc/cc/clang")
fi
if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
  missing+=("curl/wget")
fi
if [ "${#missing[@]}" -gt 0 ]; then
  printf '[ymm4] error: missing build tools: %s\n' "${missing[*]}" >&2
  cat >&2 <<'EOF'
Install them with your package manager, for example:
  Debian/Ubuntu: sudo apt install build-essential flex bison m4 patch xz-utils curl
  Arch/CachyOS:  sudo pacman -S base-devel flex bison m4 patch xz curl
  Fedora:        sudo dnf install gcc make flex bison m4 patch xz curl
(If you only want to run YMM4Linux without building Wine, publish/use the
 prebuilt wine overlay release asset or set YMM4_PATCHED_WINE_ARCHIVE.)
EOF
  exit 1
fi

CACHE="$(ymm4_cache_dir)"
BUILD_ROOT="$CACHE/build"
TOOLCHAIN_ROOT="$CACHE/toolchains"
mkdir -p "$BUILD_ROOT" "$TOOLCHAIN_ROOT"

# --- Cross compiler ---------------------------------------------------------
if [ -n "${YMM4_LLVM_MINGW_BIN:-}" ]; then
  MINGW_BIN="$YMM4_LLVM_MINGW_BIN"
elif [ -n "${YMM4_LLVM_MINGW_DIR:-}" ]; then
  MINGW_BIN="$YMM4_LLVM_MINGW_DIR/bin"
elif command -v x86_64-w64-mingw32-clang >/dev/null 2>&1; then
  MINGW_BIN="$(dirname "$(command -v x86_64-w64-mingw32-clang)")"
elif command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
  MINGW_BIN="$(dirname "$(command -v x86_64-w64-mingw32-gcc)")"
else
  LLVM_ARCHIVE="$CACHE/${LLVM_MINGW_DIR_NAME}.tar.xz"
  ymm4_download "$LLVM_MINGW_URL" "$LLVM_ARCHIVE" "$LLVM_MINGW_SHA256"
  LLVM_DIR="$TOOLCHAIN_ROOT/$LLVM_MINGW_DIR_NAME"
  if [ ! -x "$LLVM_DIR/bin/x86_64-w64-mingw32-clang" ]; then
    log "extracting llvm-mingw ${LLVM_MINGW_VERSION}"
    tmp="$(mktemp -d "$TOOLCHAIN_ROOT/.extract.XXXXXX")"
    tar -xJf "$LLVM_ARCHIVE" -C "$tmp"
    [ -x "$tmp/$LLVM_MINGW_DIR_NAME/bin/x86_64-w64-mingw32-clang" ] \
      || { rm -rf "$tmp"; die "unexpected llvm-mingw archive layout"; }
    rm -rf "$LLVM_DIR"
    mv "$tmp/$LLVM_MINGW_DIR_NAME" "$LLVM_DIR"
    rmdir "$tmp"
  fi
  MINGW_BIN="$LLVM_DIR/bin"
fi
if [ ! -x "$MINGW_BIN/x86_64-w64-mingw32-clang" ] \
    && [ ! -x "$MINGW_BIN/x86_64-w64-mingw32-gcc" ] \
    && [ ! -x "$MINGW_BIN/x86_64-w64-mingw32-clang.exe" ] \
    && [ ! -x "$MINGW_BIN/x86_64-w64-mingw32-gcc.exe" ]; then
  die "MinGW-w64 x86_64 cross compiler not found in $MINGW_BIN"
fi

# --- Wine source + patches --------------------------------------------------
SRC_ARCHIVE="$CACHE/$WINE_SOURCE_ASSET"
ymm4_download "$WINE_SOURCE_URL" "$SRC_ARCHIVE" "$WINE_SOURCE_SHA256"
SRC="$BUILD_ROOT/wine-source"
if [ ! -f "$SRC/.ymm4-patches" ] || [ "$(cat "$SRC/.ymm4-patches")" != "$PATCH_REVISION" ]; then
  log "extracting Wine source (commit ${WINE_COMMIT})"
  rm -rf "$SRC"
  mkdir -p "$SRC"
  tar -xJf "$SRC_ARCHIVE" --strip-components=1 -C "$SRC"

  # Order matters: 0004 is the base d2d1 fork patch, 0007-0010 build on it;
  # dwrite/wined3d patches are applied afterwards and 0011 builds on 0006.
  PATCHES=(
    0004-wine-d2d1-fork-yymm4.patch
    0007-wine-d2d1-image-world-bounds.patch
    0008-wine-d2d1-effects-support.patch
    0009-wine-d2d1-filters.patch
    0010-wine-d2d1-drawimage-composite.patch
    0005-wine-dwrite-fontset-properties.patch
    0006-wine-wined3d-present-paths.patch
    0011-wine-wined3d-persistent-child-frame.patch
    0012-wine-fontconfig-runtime-reload.patch
  )
  for p in "${PATCHES[@]}"; do
    [ -f "$ROOT/patches/$p" ] || die "patch not found: patches/$p"
    log "applying $p"
    patch -d "$SRC" -p1 --batch --forward < "$ROOT/patches/$p" >/dev/null \
      || die "failed to apply patches/$p"
  done
  printf '%s\n' "$PATCH_REVISION" > "$SRC/.ymm4-patches"
fi

# --- Configure + build ------------------------------------------------------
export PATH="$MINGW_BIN:$PATH"
if [ ! -f "$SRC/Makefile" ]; then
  log "configuring Wine for x86_64 (this takes a minute)"
  if ! (cd "$SRC" && ./configure --enable-archs=x86_64 > "$BUILD_ROOT/configure.log" 2>&1); then
    tail -n 50 "$BUILD_ROOT/configure.log" >&2 || true
    die "Wine configure failed (log: $BUILD_ROOT/configure.log)"
  fi
fi

log "building patched d2d1/dwrite/wined3d (jobs: $JOBS)"
make -C "$SRC" -j"$JOBS" \
  dlls/d2d1/x86_64-windows/d2d1.dll \
  dlls/dwrite/x86_64-windows/dwrite.dll \
  dlls/dwrite/dwrite.so \
  dlls/wined3d/x86_64-windows/wined3d.dll \
  dlls/win32u/x86_64-windows/win32u.dll \
  dlls/win32u/win32u.so

D2D1_DLL="$SRC/dlls/d2d1/x86_64-windows/d2d1.dll"
DWRITE_DLL="$SRC/dlls/dwrite/x86_64-windows/dwrite.dll"
DWRITE_SO="$SRC/dlls/dwrite/dwrite.so"
WINED3D_DLL="$SRC/dlls/wined3d/x86_64-windows/wined3d.dll"
WIN32U_DLL="$SRC/dlls/win32u/x86_64-windows/win32u.dll"
WIN32U_SO="$SRC/dlls/win32u/win32u.so"
for f in "$D2D1_DLL" "$DWRITE_DLL" "$DWRITE_SO" "$WINED3D_DLL" "$WIN32U_DLL" "$WIN32U_SO"; do
  [ -s "$f" ] || die "build output missing: $f"
done

if [ "$DO_INSTALL" = 1 ]; then
  if [ ! -x "$WINE_DIR/bin/wine" ]; then
    log "Wine runtime not found at $WINE_DIR; skipping install (run scripts/bootstrap.sh first or pass --no-install)"
  else
    mkdir -p "$WINE_DIR/lib/wine/x86_64-windows" "$WINE_DIR/lib/wine/x86_64-unix"
    install -m 0644 "$D2D1_DLL" "$WINE_DIR/lib/wine/x86_64-windows/d2d1.dll"
    install -m 0644 "$DWRITE_DLL" "$WINE_DIR/lib/wine/x86_64-windows/dwrite.dll"
    install -m 0644 "$WINED3D_DLL" "$WINE_DIR/lib/wine/x86_64-windows/wined3d.dll"
    install -m 0644 "$WIN32U_DLL" "$WINE_DIR/lib/wine/x86_64-windows/win32u.dll"
    install -m 0755 "$DWRITE_SO" "$WINE_DIR/lib/wine/x86_64-unix/dwrite.so"
    install -m 0755 "$WIN32U_SO" "$WINE_DIR/lib/wine/x86_64-unix/win32u.so"
    ymm4_mark_wine_patched "$WINE_DIR"
    log "installed patched DLLs into $WINE_DIR"
  fi
fi

if [ "$DO_PACKAGE" = 1 ]; then
  mkdir -p "$(dirname "$PACKAGE_OUT")"
  stage="$(mktemp -d "$BUILD_ROOT/overlay-stage.XXXXXX")"
  mkdir -p "$stage/lib/wine/x86_64-windows" "$stage/lib/wine/x86_64-unix"
  install -m 0644 "$D2D1_DLL" "$stage/lib/wine/x86_64-windows/d2d1.dll"
  install -m 0644 "$DWRITE_DLL" "$stage/lib/wine/x86_64-windows/dwrite.dll"
  install -m 0644 "$WINED3D_DLL" "$stage/lib/wine/x86_64-windows/wined3d.dll"
  install -m 0644 "$WIN32U_DLL" "$stage/lib/wine/x86_64-windows/win32u.dll"
  install -m 0755 "$DWRITE_SO" "$stage/lib/wine/x86_64-unix/dwrite.so"
  install -m 0755 "$WIN32U_SO" "$stage/lib/wine/x86_64-unix/win32u.so"
  printf '%s\n' "$PATCH_REVISION" > "$stage/.ymm4-patch-revision"
  tmp_out="${PACKAGE_OUT}.tmp.$$"
  tar -cJf "$tmp_out" -C "$stage" .ymm4-patch-revision lib
  mv -f "$tmp_out" "$PACKAGE_OUT"
  rm -rf "$stage"
  log "created Wine overlay package: $PACKAGE_OUT"
fi
