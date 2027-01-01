#!/usr/bin/env bash
# Shared constants and helpers for YMM4Linux scripts. Source this file.

WINE_COMMIT="72a2955fc3f6ebabddff460865d9e4168bea94e1"
WINE_RELEASE_TAG="build-11.0-1428-g72a2955fc3"
WINE_RUNTIME_ASSET="wine-d2d1-dcomp-11.0-1428-g72a2955fc3-x86_64.tar.xz"
WINE_SOURCE_ASSET="wine-d2d1-dcomp-11.0-1428-g72a2955fc3-source.tar.xz"
WINE_RUNTIME_URL="https://github.com/giang17/wine/releases/download/${WINE_RELEASE_TAG}/${WINE_RUNTIME_ASSET}"
WINE_SOURCE_URL="https://github.com/giang17/wine/releases/download/${WINE_RELEASE_TAG}/${WINE_SOURCE_ASSET}"
WINE_RUNTIME_SHA256="d08042479ba446ecf81309d5c2268b63b66c764bf39dc00743f86ae11003bdac"
WINE_SOURCE_SHA256="cea695a17a962a784eb9086fb3b174dde3a0fb2cabe0d2ee33c8822deabcddd4"

LLVM_MINGW_VERSION="20261215"
LLVM_MINGW_DIR_NAME="llvm-mingw-${LLVM_MINGW_VERSION}-ucrt-ubuntu-22.04-x86_64"
LLVM_MINGW_URL="https://github.com/mstorsjo/llvm-mingw/releases/download/${LLVM_MINGW_VERSION}/${LLVM_MINGW_DIR_NAME}.tar.xz"
LLVM_MINGW_SHA256="7f4e94c4c3a22644d55d161c15c3c0cb4aae2373a83af87e460bb8c0af7058be"

YMM4_LITE_URL="https://files.manjubox.net/YukkuriMovieMaker_v4_Lite.zip"

# Revision of patches/ applies to the Wine fork. Bump this whenever patches change.
PATCH_REVISION="0012"
WINE_OVERLAY_ASSET="ymm4linux-wine-overlay.tar.xz"

log() {
  printf '[ymm4] %s\n' "$*" >&2
}

die() {
  printf '[ymm4] error: %s\n' "$*" >&2
  exit 1
}

ymm4_cache_dir() {
  local dir="${YMM4_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/ymm4linux}"
  mkdir -p "$dir"
  printf '%s\n' "$dir"
}

ymm4_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    python3 - "$1" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], 'rb') as f:
    for chunk in iter(lambda: f.read(1024 * 1024), b''):
        h.update(chunk)
print(h.hexdigest())
PY
  fi
}

ymm4_download() {
  local url="$1" dest="$2" sha="${3:-}"
  mkdir -p "$(dirname "$dest")"
  if [ -s "$dest" ]; then
    if [ -z "$sha" ] || [ "$(ymm4_sha256 "$dest")" = "$sha" ]; then
      return 0
    fi
    log "cached file checksum mismatch, downloading again: $(basename "$dest")"
    rm -f "$dest"
  fi
  local part="$dest.part.$$"
  rm -f "$part"
  log "downloading: $url"
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 -o "$part" "$url" \
      || { rm -f "$part"; die "download failed: $url"; }
  elif command -v wget >/dev/null 2>&1; then
    wget -O "$part" "$url" \
      || { rm -f "$part"; die "download failed: $url"; }
  else
    die "curl or wget is required to download $url"
  fi
  if [ -n "$sha" ]; then
    local actual
    actual="$(ymm4_sha256 "$part")"
    if [ "$actual" != "$sha" ]; then
      rm -f "$part"
      die "checksum mismatch for $(basename "$dest"): expected $sha, got $actual"
    fi
  fi
  mv -f "$part" "$dest"
}

ymm4_repo_slug() {
  local root="${1:-}"
  local url=""
  if [ -n "${YMM4_GITHUB_REPO:-}" ]; then
    printf '%s\n' "$YMM4_GITHUB_REPO"
    return 0
  fi
  if [ -n "$root" ] && command -v git >/dev/null 2>&1; then
    url="$(git -C "$root" config --get remote.origin.url 2>/dev/null | head -n 1 || true)"
  fi
  if [ -z "$url" ]; then
    return 0
  fi
  local rest
  case "$url" in
    https://github.com/*) rest="${url#https://github.com/}" ;;
    http://github.com/*) rest="${url#http://github.com/}" ;;
    git@github.com:*) rest="${url#git@github.com:}" ;;
    ssh://git@github.com/*) rest="${url#ssh://git@github.com/}" ;;
    *) return 0 ;;
  esac
  rest="${rest%.git}"
  rest="${rest%/}"
  if [[ "$rest" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    printf '%s\n' "$rest"
  fi
}

ymm4_wine_is_patched() {
  local dir="$1" f
  [ -x "$dir/bin/wine" ] || return 1
  [ "$(cat "$dir/.ymm4-patch-revision" 2>/dev/null || true)" = "$PATCH_REVISION" ] || return 1
  for f in \
    lib/wine/x86_64-windows/d2d1.dll \
    lib/wine/x86_64-windows/dwrite.dll \
    lib/wine/x86_64-windows/wined3d.dll \
    lib/wine/x86_64-windows/win32u.dll \
    lib/wine/x86_64-unix/dwrite.so \
    lib/wine/x86_64-unix/win32u.so
  do
    [ -s "$dir/$f" ] || return 1
  done
  return 0
}

ymm4_mark_wine_patched() {
  mkdir -p "$1"
  printf '%s\n' "$PATCH_REVISION" > "$1/.ymm4-patch-revision"
}
