#!/usr/bin/env bash
# One-command setup for YMM4Linux on a fresh clone/machine.
#
# Downloads the pinned Wine fork runtime and official YMM4 Lite ZIP, installs
# the patched Direct2D/DirectWrite/wined3d DLLs (from a prebuilt release asset
# or by building from source), creates the Wine prefix, and installs the Linux
# FFmpeg bridge configuration.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

WINE_DIR="${YMM4_WINE_DIR:-$ROOT/runtime/wine-d2d1}"
APP_DEFAULT="$ROOT/YMM4-official"
SKIP_YMM4=0
REBUILD_WINE=0
USE_PREBUILT=1

usage() {
  cat <<EOF
Usage: $0 [options]

Options:
  --skip-ymm4       Do not download/set up YMM4-official
  --rebuild-wine    Ignore installed/overlay DLLs and build Wine DLLs from source
  --no-prebuilt     Do not try the GitHub Release Wine overlay; build from source
  -h, --help        Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-ymm4) SKIP_YMM4=1 ;;
    --rebuild-wine) REBUILD_WINE=1 ;;
    --no-prebuilt) USE_PREBUILT=0 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done
if [ "${YMM4_USE_PREBUILT:-1}" = "0" ]; then
  USE_PREBUILT=0
fi

cleanup_paths=()
cleanup() {
  local p
  for p in "${cleanup_paths[@]:-}"; do
    [ -n "$p" ] && rm -rf "$p" 2>/dev/null || true
  done
}
trap cleanup EXIT

for cmd in tar xz python3; do
  command -v "$cmd" >/dev/null 2>&1 \
    || die "required command not found: $cmd (install tar/xz-utils/python3)"
done
if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
  die "curl or wget is required"
fi

CACHE="$(ymm4_cache_dir)"

# --- 1. Wine runtime (upstream prebuilt giang17/wine release) ---------------
if [ ! -x "$WINE_DIR/bin/wine" ]; then
  log "installing Wine runtime: ${WINE_RELEASE_TAG} (${WINE_COMMIT:0:10})"
  archive="$CACHE/$WINE_RUNTIME_ASSET"
  ymm4_download "$WINE_RUNTIME_URL" "$archive" "$WINE_RUNTIME_SHA256"
  parent="$(dirname "$WINE_DIR")"
  mkdir -p "$parent"
  tmp="$(mktemp -d "$parent/.wine-extract.XXXXXX")"
  cleanup_paths+=("$tmp")
  log "extracting Wine runtime into $WINE_DIR"
  tar -xJf "$archive" --strip-components=1 -C "$tmp"
  [ -x "$tmp/bin/wine" ] || die "unexpected Wine runtime archive layout"
  if [ -e "$WINE_DIR" ]; then
    if [ -d "$WINE_DIR" ] && [ -z "$(ls -A "$WINE_DIR" 2>/dev/null)" ]; then
      rmdir "$WINE_DIR"
    else
      die "Wine runtime path exists but is incomplete: $WINE_DIR (remove it and rerun)"
    fi
  fi
  mv "$tmp" "$WINE_DIR"
  cleanup_paths=()
else
  log "Wine runtime already present: $WINE_DIR"
fi

# --- 2. Patched Direct2D / DirectWrite / wined3d DLLs -----------------------
if [ "$REBUILD_WINE" = 0 ] && ymm4_wine_is_patched "$WINE_DIR"; then
  log "patched Wine DLLs already installed (patch revision $PATCH_REVISION)"
else
  installed=0
  if [ "$REBUILD_WINE" = 0 ]; then
    if [ -n "${YMM4_PATCHED_WINE_ARCHIVE:-}" ]; then
      [ -f "$YMM4_PATCHED_WINE_ARCHIVE" ] \
        || die "YMM4_PATCHED_WINE_ARCHIVE not found: $YMM4_PATCHED_WINE_ARCHIVE"
      "$SCRIPT_DIR/install-wine-overlay.sh" --wine-dir "$WINE_DIR" "$YMM4_PATCHED_WINE_ARCHIVE"
      installed=1
    elif [ -f "$ROOT/dist/$WINE_OVERLAY_ASSET" ]; then
      "$SCRIPT_DIR/install-wine-overlay.sh" --wine-dir "$WINE_DIR" "$ROOT/dist/$WINE_OVERLAY_ASSET"
      installed=1
    elif [ "$USE_PREBUILT" = 1 ]; then
      slug="$(ymm4_repo_slug "$ROOT")"
      if [ -n "$slug" ]; then
        url="https://github.com/$slug/releases/latest/download/$WINE_OVERLAY_ASSET"
        cache_asset="$CACHE/overlay-${slug//\//-}.tar.xz"
        part="$cache_asset.part.$$"
        log "checking GitHub Release for prebuilt Wine overlay ($slug)"
        if command -v curl >/dev/null 2>&1; then
          if curl -fsSL --retry 1 --connect-timeout 10 --max-time 600 -o "$part" "$url" 2>/dev/null; then
            mv -f "$part" "$cache_asset"
            if "$SCRIPT_DIR/install-wine-overlay.sh" --wine-dir "$WINE_DIR" "$cache_asset"; then
              installed=1
            else
              rm -f "$cache_asset"
              log "prebuilt Wine overlay is stale/unusable; falling back to source build"
            fi
          else
            rm -f "$part"
            log "no prebuilt Wine overlay release asset found; falling back to source build"
          fi
        fi
      fi
    fi
  fi

  if [ "$installed" = 0 ]; then
    log "building patched Wine DLLs from source (first run only; cached afterwards)"
    "$SCRIPT_DIR/build-wine.sh" --jobs "${YMM4_JOBS:-$(nproc 2>/dev/null || echo 2)}"
  fi
fi

# --- 3. Official YMM4 Lite --------------------------------------------------
if [ "$SKIP_YMM4" = 0 ]; then
  if [ ! -f "$APP_DEFAULT/YukkuriMovieMaker.exe" ]; then
    if [ -e "$APP_DEFAULT" ] && [ -n "$(ls -A "$APP_DEFAULT" 2>/dev/null)" ]; then
      die "YMM4 folder exists without YukkuriMovieMaker.exe: $APP_DEFAULT (remove it and rerun)"
    fi
    zip_url="${YMM4_ZIP_URL:-$YMM4_LITE_URL}"
    case "$zip_url" in
      "$YMM4_LITE_URL") zip_file="$CACHE/ymm4-lite.zip" ;;
      *) zip_file="$CACHE/$(basename "${zip_url%%\?*}")" ;;
    esac
    ymm4_download "$zip_url" "$zip_file"
    log "extracting official YMM4 Lite"
    tmp="$(mktemp -d "$ROOT/.ymm4-extract.XXXXXX")"
    cleanup_paths+=("$tmp")
    if command -v unzip >/dev/null 2>&1; then
      unzip -q "$zip_file" -d "$tmp" || die "failed to extract YMM4 ZIP"
    else
      python3 -m zipfile -e "$zip_file" "$tmp" || die "failed to extract YMM4 ZIP"
    fi
    [ -f "$tmp/YukkuriMovieMaker.exe" ] || die "unexpected YMM4 ZIP layout"
    if [ -d "$APP_DEFAULT" ]; then
      rmdir "$APP_DEFAULT" 2>/dev/null || die "cannot replace non-empty $APP_DEFAULT"
    fi
    mv "$tmp" "$APP_DEFAULT"
    cleanup_paths=()
    log "installed YMM4 Lite: $APP_DEFAULT"
  else
    log "YMM4 Lite already present: $APP_DEFAULT"
  fi

  if [ "${YMM4_NO_FFMPEG_SHIM:-0}" != "1" ] && [ -w "$APP_DEFAULT" ]; then
    "$SCRIPT_DIR/set-ffmpeg-writer.sh" --if-missing "$APP_DEFAULT" || true
  fi
fi

# --- 4. Wine prefix + FFmpeg bridge -----------------------------------------
log "configuring Wine prefix"
"$SCRIPT_DIR/setup.sh"

if [ "$SKIP_YMM4" = 0 ] && [ "${YMM4_NO_FFMPEG_SHIM:-0}" != "1" ] \
    && [ -w "$APP_DEFAULT" ] && [ -d "$APP_DEFAULT/Resources/bin/x64/ffmpeg" ]; then
  "$SCRIPT_DIR/install-ffmpeg-shim.sh" "$APP_DEFAULT" \
    || log "warning: could not install FFmpeg bridge shim"
fi

if ! command -v ffmpeg >/dev/null 2>&1; then
  log "note: host ffmpeg was not found in PATH; install ffmpeg to enable encoding"
fi

log "setup complete. Launch with: $ROOT/ymm4"
