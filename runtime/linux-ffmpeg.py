#!/usr/bin/env python3
"""Host Linux FFmpeg bridge server for the YMM4 Windows FFmpeg shim.

The Windows PE shim (`runtime/ffmpeg-shim/ffmpeg.exe`) connects to this
server over localhost and relays argv plus stdin/stdout/stderr.  This script
translates YMM4's Windows `ffmpeg.exe` invocations to the host Linux ffmpeg:

  * `-version` is rewritten so its libav* major versions match the DLLs
    bundled with YMM4 (YMM4 rejects the user FFmpeg folder otherwise).
  * hardware encoder probes (NVENC / QSV / AMF) are mapped to VAAPI on
    Intel/AMD GPUs (or passed through on NVIDIA) and actually test-encoded.
  * hardware encode commands are translated to `h264_vaapi` (CQP) with a
    QP derived from quality or bitrate/resolution/FPS; when hardware is not
    available/disabled, `h264` becomes `libx264 -preset veryfast`.
  * Windows `X:\\...` paths are converted to their Linux locations.

Environment:
  YMM4_LINUX_FFMPEG_PORT     TCP port to listen on (or use --port)
  YMM4_LINUX_FFMPEG_BIN      Linux ffmpeg binary (default: ffmpeg in PATH)
  YMM4_LINUX_FFMPEG_LOG      optional JSONL log of every invocation
  YMM4_LINUX_X264_PRESET     x264 preset for software fallback (veryfast)
  YMM4_VAAPI_DEVICE          /dev/dri/renderD* (default: renderD128)
  YMM4_VAAPI_QP              fixed CQP value (overrides derivation)
  YMM4_APP_DIR               working directory for relative paths
"""

import argparse
import json
import math
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time

MAGIC = 0x594D4D46  # "YMMF"
STDIN = 0
STDOUT = 1
STDERR = 2
EXIT = 3
STDIN_EOF = 4

# Must match FFmpeg.AutoGen.ffmpeg.LibraryVersionMap in the bundled YMM4.
BUNDLED_VERSION_MAJORS = {
    "libavcodec": 62,
    "libavdevice": 62,
    "libavfilter": 11,
    "libavformat": 62,
    "libavutil": 60,
    "libswresample": 6,
    "libswscale": 9,
}

HW_H264 = {"h264_nvenc", "h264_qsv", "h264_amf", "h264_vaapi"}
HW_AV1 = {"av1_nvenc", "av1_qsv", "av1_amf", "av1_vaapi"}
GENERIC_H264 = {"h264", "libx264", "libopenh264", "x264", "avc"}
GENERIC_AV1 = {"av1", "libaom-av1", "libaom", "libsvtav1", "librav1e", "rav1e"}

CODEC_OPTS = {"-c:v", "-codec:v", "-vcodec"}
RATE_OPTS = {
    "-rc", "-b:v", "-b", "-global_quality", "-cq", "-crf:v", "-crf",
    "-qp", "-qp_i", "-qp_p", "-qp_b", "-q:v", "-qscale:v",
    "-maxrate", "-maxrate:v", "-bufsize", "-bufsize:v",
    "-preset", "-preset:v", "-tune", "-tune:v",
}
QUALITY_OPTS = {"-global_quality", "-cq", "-crf:v", "-crf", "-qp", "-qp_i", "-q:v", "-qscale:v"}
BITRATE_OPTS = {"-b:v", "-b"}
FILTER_OPTS = {"-vf", "-filter:v", "-filter"}
PIXFMT_OPTS = {"-pix_fmt", "-pix_fmt:v"}

_log_lock = threading.Lock()


def log(msg):
    sys.stderr.write(f"[linux-ffmpeg] {msg}\n")
    sys.stderr.flush()


def append_log(entry):
    path = os.environ.get("YMM4_LINUX_FFMPEG_LOG")
    if not path:
        return
    try:
        line = json.dumps(entry, ensure_ascii=False)
        with _log_lock:
            with open(path, "a", encoding="utf-8") as f:
                f.write(line + "\n")
    except Exception:
        pass


def parse_bitrate(value):
    if value is None:
        return None
    m = re.match(r"^\s*([0-9]*\.?[0-9]+)\s*([kKmMgG]?)\s*$", str(value))
    if not m:
        return None
    num = float(m.group(1))
    mult = {"": 1, "k": 1000, "m": 1000000, "g": 1000000000}[m.group(2).lower()]
    return int(num * mult)


def parse_number(value, default=None):
    if value is None:
        return default
    m = re.match(r"^\s*([0-9]*\.?[0-9]+)", str(value))
    if not m:
        return default
    try:
        return float(m.group(1))
    except ValueError:
        return default


def convert_win_path(arg, env):
    """Convert X:\\... to the corresponding Linux path via Wine dosdevices."""
    if len(arg) < 3 or not arg[0].isalpha() or arg[1] != ":" or arg[2] not in "\\/":
        return arg
    drive = arg[0].lower()
    rest = arg[3:].replace("\\", "/")
    prefix = env.get("WINEPREFIX", "")
    base = None
    if prefix:
        link = os.path.join(prefix, "dosdevices", drive + ":")
        try:
            if os.path.islink(link):
                target = os.readlink(link)
                if not os.path.isabs(target):
                    target = os.path.normpath(os.path.join(os.path.dirname(link), target))
                base = target
        except OSError:
            base = None
        if base is None:
            if drive == "c":
                base = os.path.join(prefix, "drive_c")
            elif drive == "z":
                base = "/"
    if not base:
        return arg
    return os.path.normpath(os.path.join(base, rest.lstrip("/")))


def find_codec(args):
    codec = None
    for i, tok in enumerate(args[:-1]):
        if tok in CODEC_OPTS:
            codec = args[i + 1].strip().lower()
    return codec


def has_null_output(args):
    for i, tok in enumerate(args[:-1]):
        if tok == "-f" and args[i + 1].strip().lower() == "null":
            return True
    return False


def extract_resolution_fps(args):
    width = height = fps = None
    for i, tok in enumerate(args):
        val = None
        if tok in ("-s", "-video_size") and i + 1 < len(args):
            val = args[i + 1]
        elif tok == "-r" and i + 1 < len(args):
            try:
                fps = float(args[i + 1])
            except ValueError:
                pass
        if val:
            m = re.match(r"^(\d+)x(\d+)$", val)
            if m:
                width, height = int(m.group(1)), int(m.group(2))
        # lavfi color=c=black:s=1920x1080:r=60
        m = re.search(r"s=(\d+)x(\d+)", tok)
        if m:
            width, height = int(m.group(1)), int(m.group(2))
        m = re.search(r":r=([0-9]*\.?[0-9]+)", tok)
        if m and tok.startswith("color="):
            try:
                fps = float(m.group(1))
            except ValueError:
                pass
    return width, height, fps


def compute_vaapi_qp(quality, bitrate, width, height, fps, env):
    override = env.get("YMM4_VAAPI_QP")
    if override:
        try:
            return max(0, min(51, int(round(float(override)))))
        except ValueError:
            pass
    if quality is not None:
        # YMM4's qsv global_quality / nvenc cq / amf qp are all on a 0..51-ish
        # scale for H.264; use the same number for iHD CQP.
        return max(1, min(51, int(round(quality))))
    if bitrate and width and height and fps:
        bpp = float(bitrate) / float(width * height * fps)
        # Calibrated against the documented example: 1920x1080@60 10Mbps -> 24,
        # 640x360@30 1Mbps -> 18.
        qp = 24.0 - 7.0 * math.log2(max(bpp, 1e-9) / 0.0804)
        return max(14, min(42, int(round(qp))))
    return 23


def detect_gpu_vendor(device):
    candidates = []
    if device:
        devname = os.path.basename(device)
        candidates.append(f"/sys/class/drm/{devname}/device/vendor")
    for entry in sorted(os.listdir("/dev/dri")) if os.path.isdir("/dev/dri") else []:
        if entry.startswith("renderD"):
            candidates.append(f"/sys/class/drm/{entry}/device/vendor")
    candidates.append("/sys/class/drm/card0/device/vendor")
    for path in candidates:
        try:
            with open(path, "r") as f:
                v = f.read().strip().lower()
            if v in ("0x8086", "0x1002", "0x10de"):
                return {"0x8086": "intel", "0x1002": "amd", "0x10de": "nvidia"}[v]
        except OSError:
            continue
    return None


def pick_vaapi_device(env):
    dev = env.get("YMM4_VAAPI_DEVICE")
    if dev:
        return dev
    dri = "/dev/dri"
    if os.path.isdir(dri):
        renders = sorted(e for e in os.listdir(dri) if e.startswith("renderD"))
        for name in renders:
            p = os.path.join(dri, name)
            if os.access(p, os.R_OK | os.W_OK):
                return p
    return None


def ffmpeg_bin(env):
    return env.get("YMM4_LINUX_FFMPEG_BIN") or shutil.which("ffmpeg") or "ffmpeg"


def hardware_mode(codec, env):
    """Decide how YMM4's requested hardware encoder is realised here."""
    device = pick_vaapi_device(env)
    vendor = detect_gpu_vendor(device)
    if "nvenc" in codec:
        if vendor == "nvidia":
            return ("native", None)
        return ("unsupported", "No NVIDIA NVENC device found")
    if "amf" in codec:
        if vendor == "amd" and device:
            return ("vaapi", device)
        return ("unsupported", "No AMD AMF/VAAPI device found")
    if "qsv" in codec:
        if vendor == "intel" and device:
            return ("vaapi", device)
        return ("unsupported", "No Intel QSV/VAAPI device found")
    if "vaapi" in codec:
        if device:
            return ("vaapi", device)
        return ("unsupported", "No VAAPI render device found")
    return ("unsupported", "Unsupported hardware encoder")


def build_vaapi_args(args, target_codec, device, env):
    """Rewrite a YMM4 hardware probe/encode command to h264_vaapi/av1_vaapi."""
    body = args[:-1]
    output = args[-1]
    out = ["-vaapi_device", device]
    seen_input = False
    quality = None
    bitrate = None
    existing_vf = None
    i = 0
    n = len(body)
    while i < n:
        tok = body[i]
        nxt = body[i + 1] if i + 1 < n else None
        if tok == "-i":
            seen_input = True
            out.append(tok)
            if nxt is not None:
                out.append(nxt)
                i += 2
            else:
                i += 1
            continue
        if tok in CODEC_OPTS and nxt is not None:
            out.extend([tok, target_codec])
            i += 2
            continue
        if seen_input and tok in PIXFMT_OPTS:
            i += 2
            continue
        if tok in RATE_OPTS and nxt is not None:
            if tok in QUALITY_OPTS:
                q = parse_number(nxt)
                if q is not None:
                    quality = q
            if tok in BITRATE_OPTS:
                b = parse_bitrate(nxt)
                if b is not None:
                    bitrate = b
            i += 2
            continue
        if seen_input and tok in FILTER_OPTS and nxt is not None:
            existing_vf = nxt
            i += 2
            continue
        out.append(tok)
        i += 1

    width, height, fps = extract_resolution_fps(args)
    qp = compute_vaapi_qp(quality, bitrate, width, height, fps, env)
    vf = "format=nv12,hwupload"
    if existing_vf:
        vf = f"{existing_vf},{vf}"
    out.extend(["-vf", vf, "-rc_mode", "CQP", "-qp", str(qp)])
    out.append(output)
    return out, qp


def build_x264_args(args, env):
    """Rewrite generic h264 / libx264 software encode to libx264."""
    body = args[:-1]
    output = args[-1]
    out = []
    has_preset = False
    has_pixfmt = False
    seen_input = False
    i = 0
    n = len(body)
    while i < n:
        tok = body[i]
        nxt = body[i + 1] if i + 1 < n else None
        if tok == "-i":
            seen_input = True
            out.append(tok)
            if nxt is not None:
                out.extend([nxt])
                i += 2
            else:
                i += 1
            continue
        if tok in CODEC_OPTS and nxt is not None:
            value = nxt.strip().lower()
            if value in GENERIC_H264:
                out.extend([tok, "libx264"])
            else:
                out.extend([tok, nxt])
            i += 2
            continue
        if seen_input and tok in PIXFMT_OPTS and nxt is not None:
            has_pixfmt = True
            out.extend([tok, nxt])
            i += 2
            continue
        if tok in ("-crf:v",) and nxt is not None:
            out.extend(["-crf", nxt])
            i += 2
            continue
        if tok in ("-preset", "-preset:v") and nxt is not None:
            has_preset = True
            out.extend([tok, nxt])
            i += 2
            continue
        out.append(tok)
        i += 1
    extra = []
    if not has_preset:
        preset = env.get("YMM4_LINUX_X264_PRESET") or "veryfast"
        extra += ["-preset", preset]
    if not has_pixfmt:
        extra += ["-pix_fmt", "yuv420p"]
    out.extend(extra)
    out.append(output)
    return out


def build_av1_soft_args(args, env):
    body = args[:-1]
    output = args[-1]
    out = []
    has_preset = False
    i = 0
    n = len(body)
    while i < n:
        tok = body[i]
        nxt = body[i + 1] if i + 1 < n else None
        if tok == "-i":
            out.append(tok)
            if nxt is not None:
                out.append(nxt)
                i += 2
            else:
                i += 1
            continue
        if tok in CODEC_OPTS and nxt is not None:
            value = nxt.strip().lower()
            out.extend([tok, "libsvtav1" if value in GENERIC_AV1 else nxt])
            i += 2
            continue
        if tok == "-crf:v" and nxt is not None:
            out.extend(["-crf", nxt])
            i += 2
            continue
        if tok in ("-preset", "-preset:v") and nxt is not None:
            has_preset = True
            out.extend([tok, nxt])
            i += 2
            continue
        out.append(tok)
        i += 1
    if not has_preset:
        out.extend(["-preset", "8"])
    out.append(output)
    return out


def translate_argv(argv, env):
    """Return (kind, payload):
    kind == 'run'  -> payload is Linux ffmpeg argv (without binary)
    kind == 'fail' -> payload is error message; exit code 1
    """
    args = [convert_win_path(a, env) for a in argv]

    # `ffmpeg -version` is used by YMM4 to verify user FFmpeg DLL compatibility.
    if any(a == "-version" for a in args) and not any(a == "-i" for a in args):
        return ("version", None)

    codec = find_codec(args)
    if codec is None:
        return ("run", args)

    probe = has_null_output(args) and any(a == "-f" and i + 1 < len(args) and args[i + 1] == "lavfi" for i, a in enumerate(args))

    if codec in HW_H264 or codec in HW_AV1:
        mode, payload = hardware_mode(codec, env)
        if mode == "native":
            return ("run", args)
        if mode == "unsupported":
            return ("fail", payload)
        target = "h264_vaapi" if codec in HW_H264 else "av1_vaapi"
        out, _qp = build_vaapi_args(args, target, payload, env)
        return ("run", out)

    if codec in GENERIC_H264:
        return ("run", build_x264_args(args, env))

    if codec in GENERIC_AV1:
        return ("run", build_av1_soft_args(args, env))

    # `-c copy` (muxing) and audio-only commands are run directly.
    return ("run", args)


def version_text():
    lines = ["ffmpeg version n9.1 (YMM4 Linux bridge)"]
    for name, major in BUNDLED_VERSION_MAJORS.items():
        lines.append(f"{name:<14}{major:>3}. 19.100 / {major:>3}. 19.100")
    return "\n".join(lines) + "\n"


class Conn:
    def __init__(self, sock):
        self.sock = sock
        self.lock = threading.Lock()
        self.closed = False

    def send_frame(self, stream_id, data):
        if self.closed:
            return False
        try:
            with self.lock:
                self.sock.sendall(struct.pack("!BI", stream_id, len(data)) + data)
            return True
        except OSError:
            self.closed = True
            return False

    def close(self):
        self.closed = True
        try:
            # Half-close and drain before fully closing so a still-unread
            # client->server frame cannot turn the close into a TCP RST that
            # discards the response frames we just sent (e.g. `-version`).
            self.sock.shutdown(socket.SHUT_WR)
            self.sock.settimeout(0.5)
            while self.sock.recv(65536):
                pass
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        try:
            chunk = sock.recv(n - len(buf))
        except OSError:
            return None
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def read_request(sock):
    head = recv_exact(sock, 8)
    if head is None:
        return None
    magic, argc = struct.unpack("!II", head)
    if magic != MAGIC:
        return None
    args = []
    for _ in range(argc):
        lb = recv_exact(sock, 4)
        if lb is None:
            return None
        (length,) = struct.unpack("!I", lb)
        data = recv_exact(sock, length) if length else b""
        if data is None:
            return None
        args.append(data.decode("utf-8", "surrogateescape"))
    return args


def relay_child_output(conn, pipe, stream_id):
    try:
        while True:
            chunk = pipe.read(65536)
            if not chunk:
                break
            if not conn.send_frame(stream_id, chunk):
                break
    except (OSError, ValueError):
        pass


def relay_client_stdin(conn, sock, proc):
    try:
        while True:
            head = recv_exact(sock, 5)
            if head is None:
                break
            stream_id, length = struct.unpack("!BI", head)
            data = recv_exact(sock, length) if length else b""
            if data is None:
                break
            if stream_id == STDIN_EOF:
                break
            if stream_id == STDIN and proc.stdin is not None:
                try:
                    proc.stdin.write(data)
                    proc.stdin.flush()
                except (BrokenPipeError, OSError, ValueError):
                    break
    except Exception:
        pass
    finally:
        if proc.stdin is not None:
            try:
                proc.stdin.close()
            except (OSError, ValueError):
                pass


def handle_client(sock, env):
    conn = Conn(sock)
    try:
        args = read_request(sock)
        if args is None:
            return
        started = time.time()
        kind, payload = translate_argv(args, env)
        entry = {
            "time": time.strftime("%Y-%m-%dT%H:%M:%S"),
            "argv": args,
        }
        if kind == "version":
            entry["kind"] = "version"
            append_log(entry)
            conn.send_frame(STDOUT, version_text().encode("utf-8"))
            conn.send_frame(EXIT, struct.pack("!i", 0))
            return
        if kind == "fail":
            entry["kind"] = "fail"
            entry["error"] = payload
            append_log(entry)
            conn.send_frame(STDERR, (payload + "\n").encode("utf-8"))
            conn.send_frame(EXIT, struct.pack("!i", 1))
            return

        translated = payload
        entry["kind"] = "run"
        entry["translated"] = translated
        child_env = env.copy()
        child_env.setdefault("LC_ALL", "C.UTF-8")
        cmd = [ffmpeg_bin(env)] + translated
        cwd = env.get("YMM4_APP_DIR") or None
        try:
            proc = subprocess.Popen(
                cmd,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                cwd=cwd if cwd and os.path.isdir(cwd) else None,
                env=child_env,
                bufsize=0,
            )
        except OSError as exc:
            entry["error"] = str(exc)
            append_log(entry)
            conn.send_frame(STDERR, (f"failed to start ffmpeg: {exc}\n").encode("utf-8"))
            conn.send_frame(EXIT, struct.pack("!i", 127))
            return

        t_out = threading.Thread(target=relay_child_output, args=(conn, proc.stdout, STDOUT), daemon=True)
        t_err = threading.Thread(target=relay_child_output, args=(conn, proc.stderr, STDERR), daemon=True)
        t_in = threading.Thread(target=relay_client_stdin, args=(conn, sock, proc), daemon=True)
        t_out.start()
        t_err.start()
        t_in.start()
        code = proc.wait()
        t_out.join(timeout=5)
        t_err.join(timeout=5)
        try:
            if proc.stdin is not None:
                proc.stdin.close()
        except (OSError, ValueError):
            pass
        entry["exit"] = code
        entry["elapsed"] = round(time.time() - started, 3)
        append_log(entry)
        conn.send_frame(EXIT, struct.pack("!i", code))
    except Exception as exc:
        try:
            conn.send_frame(STDERR, (f"linux-ffmpeg internal error: {exc}\n").encode("utf-8"))
            conn.send_frame(EXIT, struct.pack("!i", 1))
        except Exception:
            pass
    finally:
        conn.close()


def serve(port):
    env = os.environ.copy()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", port))
    srv.listen(16)
    log(f"listening on 127.0.0.1:{port}")
    while True:
        try:
            sock, _addr = srv.accept()
        except OSError:
            break
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        t = threading.Thread(target=handle_client, args=(sock, env), daemon=True)
        t.start()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--serve", action="store_true", help="run the relay server")
    ap.add_argument("--port", type=int, default=None)
    ap.add_argument("--translate", nargs=argparse.REMAINDER, help="debug: print translated argv and exit")
    ns = ap.parse_args()
    if ns.translate is not None:
        kind, payload = translate_argv(ns.translate, os.environ)
        if kind == "version":
            sys.stdout.write(version_text())
        elif kind == "fail":
            sys.stderr.write(payload + "\n")
            sys.exit(1)
        else:
            print(json.dumps(payload, ensure_ascii=False))
        return
    port = ns.port or int(os.environ.get("YMM4_LINUX_FFMPEG_PORT", "45123"))
    serve(port)


if __name__ == "__main__":
    main()
