#!/usr/bin/env bash
# Set an existing YMM4 installation's saved output plugin to the bundled FFmpeg writer.
# Usage: scripts/set-ffmpeg-writer.sh [--if-missing] [YMM4_DIR]
# With --if-missing, only seed defaults when no VideoFileWriter settings exist yet
# (an existing user choice is preserved).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

IF_MISSING=0
APP_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --if-missing)
      IF_MISSING=1
      ;;
    -h|--help)
      echo "Usage: $0 [--if-missing] [YMM4_DIR]"
      exit 0
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      [ -z "$APP_ARG" ] || die "unexpected argument: $1"
      APP_ARG="$1"
      ;;
  esac
  shift
done

APP_DIR="${APP_ARG:-${YMM4_DIR:-$ROOT/YMM4-official}}"
if [ ! -d "$APP_DIR" ]; then
  echo "YMM4 folder not found: $APP_DIR" >&2
  exit 2
fi
APP_DIR="$(cd "$APP_DIR" && pwd)"

if [ "$IF_MISSING" = 0 ] && [ ! -d "$APP_DIR/user/setting" ]; then
  echo "Settings folder not found: $APP_DIR/user/setting" >&2
  echo "Launch YMM4 once to create it, or use --if-missing to seed defaults." >&2
  exit 2
fi

python3 - "$APP_DIR" "$IF_MISSING" <<'PY'
import glob, json, os, re, sys

app = sys.argv[1]
if_missing = sys.argv[2] == "1"

VIDEO_NAME = "YukkuriMovieMaker.VideoFileWriter.VideoFileWriterSettings.json"
FFMPEG_NAME = "YukkuriMovieMaker.Plugin.FileSource.FFmpeg.FFmpegVideoFileWriterSettings.json"
FFMPEG_PLUGIN = "YukkuriMovieMaker.Plugin.FileSource.FFmpeg.FFmpegVideoFileWriterPlugin"

DEFAULT_VIDEO_WRITER = {
    "Category": "None",
    "Plugin": FFMPEG_PLUGIN,
    "IsCreateSub": False,
    "IsIncludeCharacterNameInSubtitles": True,
    "IsCreateVoiceList": False,
    "IsCreateTimelineResourceList": False,
    "IsCreateContentIdList": True,
    "EncodeFrom": 0,
    "EncodeTo": 0,
    "LoudnessNormalization": {
        "Version": 0,
        "Target": -15.0,
        "Mode": "DownMaximumVolume",
    },
    "Compressor": {
        "Version": 1,
        "Threshold": -18.0,
        "RatioMode": "Auto",
        "PeakLimit": -0.2,
        "Ratio": 4.0,
        "Attack": 0.006,
        "Release": 0.06,
        "IsLookAheadEnabled": True,
    },
}

DEFAULT_FFMPEG = {
    "Category": "None",
    "Width": 1920,
    "Height": 1080,
    "FPS": 60,
    "Hz": 48000,
    "Length": 300,
    "VideoBitRateMode": "Auto",
    "VideoBitRateControlMode": "CBR",
    "VideoBitRate": 10000,
    "VideoQuality": 55,
    "AudioBitRate": "kb192",
    "VideoOptions": "",
    "AudioOptions": "",
    "IsHardwareEncoderEnabled": True,
    "PresetVersion": 1,
    "Presets": [
        {"Name": "AVI", "VideoOptions": "-c:v rawvideo -f avi", "AudioOptions": "-c:a mp3 -f avi"},
        {"Name": "GIF", "VideoOptions": "-c:v gif -f gif", "AudioOptions": "-f null"},
        {"Name": "MP3", "VideoOptions": "-f null", "AudioOptions": "-c mp3 -f mp3"},
        {"Name": "MP4 / AV1+AAC", "VideoOptions": "-c:v libsvtav1 -f mp4", "AudioOptions": "-c:a aac -f mp4"},
        {"Name": "MP4 / H.264+AAC", "VideoOptions": "-c:v h264 -f mp4", "AudioOptions": "-c:a aac -f mp4"},
        {"Name": "MP4 / VP9+AAC", "VideoOptions": "-c:v vp9 -f mp4", "AudioOptions": "-c:a aac -f mp4"},
        {"Name": "WebP", "VideoOptions": "-c:v webp -f webp", "AudioOptions": "-f null"},
    ],
}

def read_json(path):
    try:
        with open(path, encoding="utf-8-sig") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}

def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8-sig") as f:
        json.dump(data, f, ensure_ascii=False, separators=(",", ":"))

def detect_version():
    exe = os.path.join(app, "YukkuriMovieMaker.exe")
    if not os.path.isfile(exe):
        return None
    with open(exe, "rb") as f:
        data = f.read()
    m = re.search(rb"(?:(?:\d\x00)+\.\x00){3}(?:\d\x00)+", data)
    if m:
        return m.group().decode("utf-16le")
    return None

setting_root = os.path.join(app, "user", "setting")
dirs = sorted(
    (d for d in glob.glob(os.path.join(setting_root, "*")) if os.path.isdir(d)),
    reverse=True,
)

video_files = [os.path.join(d, VIDEO_NAME) for d in dirs if os.path.isfile(os.path.join(d, VIDEO_NAME))]
if if_missing and video_files:
    # Preserve the existing output plugin selection.
    sys.exit(0)

seeded = False
if not dirs:
    version = detect_version()
    if not version:
        sys.exit("Could not detect YMM4 version from YukkuriMovieMaker.exe; launch YMM4 once, then rerun this script.")
    d = os.path.join(setting_root, version)
    os.makedirs(d, exist_ok=True)
    dirs = [d]
    seeded = True

for d in dirs:
    path = os.path.join(d, VIDEO_NAME)
    if os.path.isfile(path):
        data = read_json(path)
        data["Plugin"] = FFMPEG_PLUGIN
        write_json(path, data)
    else:
        write_json(path, DEFAULT_VIDEO_WRITER)
        seeded = True
    print("FFmpeg writer set:", path)

    ffpath = os.path.join(d, FFMPEG_NAME)
    if os.path.isfile(ffpath):
        ffdata = read_json(ffpath)
        ffdata["IsHardwareEncoderEnabled"] = True
        write_json(ffpath, ffdata)
    else:
        write_json(ffpath, DEFAULT_FFMPEG)
    print("FFmpeg writer settings ready:", ffpath)

if seeded:
    print("Seeded default FFmpeg writer settings in:", os.path.dirname(dirs[0]))
PY
