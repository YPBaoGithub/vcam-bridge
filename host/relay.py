#!/usr/bin/env python3
"""relay.py — host-side frame source / relay for vcam-route-a (Route A).

Connects to the phone's vcam_writer TCP server (exposed with
`adb forward tcp:8899 tcp:8899`) and streams fixed-size raw frames.

Frame protocol:
    frame_size = width * height * 2      (yuyv)
    frame_size = width * height * 3 // 2 (nv12)
    exactly frame_size bytes per frame, no header, no length prefix.

Sources:
    test         built-in color bars (no dependencies)
    raw:PATH     read frames from a raw file, looping
    video:PATH   decode with ffmpeg (-pix_fmt) — requires ffmpeg on PATH

Example:
    adb forward tcp:8899 tcp:8899
    python host/relay.py --source test --width 640 --height 480 --format yuyv
"""

import argparse
import io
import shutil
import socket
import struct
import subprocess
import sys
import time

BARS_Y = [235, 210, 170, 145, 106, 81, 41, 16]
BARS_CB = [128, 16, 166, 54, 202, 90, 240, 128]
BARS_CR = [128, 146, 16, 34, 222, 240, 110, 128]


def frame_size_for(w, h, fmt):
    if fmt == "yuyv":
        return w * h * 2
    if fmt == "nv12":
        return w * h * 3 // 2
    raise ValueError(fmt)


def make_test_frame(w, h, fmt, frame):
    return _yuyv(w, h, frame) if fmt == "yuyv" else _nv12(w, h, frame)


def _yuyv(w, h, frame):
    buf = bytearray(w * h * 2)
    for y in range(h):
        rowoff = y * w * 2
        for x in range(0, w, 2):
            b0 = (x * 8) // w
            b1 = ((x + 1) * 8) // w
            i = rowoff + x * 2
            buf[i] = BARS_Y[b0]
            buf[i + 1] = BARS_CB[b0]
            buf[i + 2] = BARS_Y[b1]
            buf[i + 3] = BARS_CR[b0]
    band = max(1, h // 16)
    v = 255 if (frame // 15) % 2 else 0
    for y in range(band):
        rowoff = y * w * 2
        for x in range(0, w, 2):
            i = rowoff + x * 2
            buf[i] = v
            buf[i + 1] = 128
            buf[i + 2] = v
            buf[i + 3] = 128
    return bytes(buf)


def _nv12(w, h, frame):
    buf = bytearray(w * h * 3 // 2)
    for y in range(h):
        rowoff = y * w
        for x in range(w):
            buf[rowoff + x] = BARS_Y[(x * 8) // w]
    uvoff = w * h
    for y in range(h // 2):
        rowoff = uvoff + y * w
        for x in range(0, w, 2):
            b = (x * 8) // w
            buf[rowoff + x] = BARS_CB[b]
            buf[rowoff + x + 1] = BARS_CR[b]
    band = max(1, h // 16)
    v = 255 if (frame // 15) % 2 else 0
    for y in range(band):
        rowoff = y * w
        for x in range(w):
            buf[rowoff + x] = v
    return bytes(buf)


def connect(host, port, timeout, retry=True):
    deadline = time.monotonic() + timeout
    while True:
        try:
            s = socket.create_connection((host, port), timeout=1.0)
            s.settimeout(None)
            return s
        except OSError as e:
            if not retry or time.monotonic() > deadline:
                raise SystemExit(
                    f"could not connect to {host}:{port}: {e}\n"
                    f"hint: on the phone run: start-writer.ps1 -Mode network\n"
                    f"      then on the PC run: adb forward tcp:{port} tcp:{port}"
                )
            time.sleep(0.25)


def _read_exact(stream, n):
    buf = b""
    while len(buf) < n:
        chunk = stream.read(n - len(buf))
        if not chunk:
            return None
        buf += chunk
    return buf


def run_raw(path, w, h, fmt, sock, fps):
    fsz = frame_size_for(w, h, fmt)
    nextt = time.monotonic()
    with open(path, "rb") as f:
        while True:
            frame = _read_exact(f, fsz)
            if frame is None:
                f.seek(0)
                frame = _read_exact(f, fsz)
                if frame is None:
                    raise SystemExit("raw source is smaller than one frame")
            sock.sendall(frame)
            nextt += 1.0 / fps
            delay = nextt - time.monotonic()
            if delay > 0:
                time.sleep(delay)


def run_video(path, w, h, fmt, sock, fps):
    if not shutil.which("ffmpeg"):
        raise SystemExit("ffmpeg not found on PATH (needed for --source video:...)")
    pix = "yuyv422" if fmt == "yuyv" else "nv12"
    cmd = [
        "ffmpeg", "-v", "error", "-re", "-stream_loop", "-1", "-i", path,
        "-an", "-vf", f"scale={w}:{h}", "-r", str(fps),
        "-f", "rawvideo", "-pix_fmt", pix, "-",
    ]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    fsz = frame_size_for(w, h, fmt)
    try:
        while True:
            frame = _read_exact(proc.stdout, fsz)
            if frame is None:
                break
            sock.sendall(frame)
    finally:
        try:
            proc.terminate()
        except OSError:
            pass
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()


def run_test(w, h, fmt, sock, fps):
    nextt = time.monotonic()
    frame_no = 0
    while True:
        sock.sendall(make_test_frame(w, h, fmt, frame_no))
        frame_no += 1
        nextt += 1.0 / fps
        delay = nextt - time.monotonic()
        if delay > 0:
            time.sleep(delay)


def make_test_jpeg(w, h, frame):
    from PIL import Image, ImageDraw

    colors = [
        (255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
        (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0),
    ]
    img = Image.new("RGB", (w, h), (0, 0, 0))
    dr = ImageDraw.Draw(img)
    bw = w / 8.0
    for i, c in enumerate(colors):
        dr.rectangle([int(i * bw), 0, int((i + 1) * bw), h], fill=c)
    if (frame // 15) % 2 == 0:
        dr.rectangle([0, 0, w, max(1, h // 16)], fill=(0, 0, 0))
    dr.text((10, max(0, h - 30)), "frame %d" % frame, fill=(255, 255, 255))
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=80)
    return buf.getvalue()


def run_test_mjpeg(w, h, sock, fps):
    nextt = time.monotonic()
    frame_no = 0
    while True:
        jpg = make_test_jpeg(w, h, frame_no)
        sock.sendall(struct.pack("!I", len(jpg)) + jpg)
        frame_no += 1
        nextt += 1.0 / fps
        delay = nextt - time.monotonic()
        if delay > 0:
            time.sleep(delay)


def main():
    ap = argparse.ArgumentParser(description="host-side frame relay for vcam-route-a")
    ap.add_argument("--source", default="test",
                    help="test | raw:PATH | video:PATH")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8899)
    ap.add_argument("--width", type=int, default=640)
    ap.add_argument("--height", type=int, default=480)
    ap.add_argument("--format", choices=["yuyv", "nv12", "mjpeg"], default="yuyv")
    ap.add_argument("--fps", type=int, default=30)
    ap.add_argument("--timeout", type=float, default=20.0)
    args = ap.parse_args()

    if args.width <= 0 or args.height <= 0 or args.width % 2 or args.height % 2:
        raise SystemExit("width/height must be positive even numbers")
    if args.fps <= 0:
        raise SystemExit("fps must be positive")

    # Keep the test stream alive across receiver restarts: reconnect automatically.
    while True:
        try:
            sock = connect(args.host, args.port, args.timeout)
        except SystemExit as e:
            print(f"[*] {e}; retrying in 2s", flush=True)
            time.sleep(2.0)
            continue
        print(f"[*] connected to {args.host}:{args.port}; source={args.source} "
              f"{args.width}x{args.height} {args.format} @ {args.fps}fps", flush=True)
        try:
            if args.format == "mjpeg":
                if args.source != "test":
                    raise SystemExit("mjpeg currently supports --source test only")
                run_test_mjpeg(args.width, args.height, sock, args.fps)
            elif args.source == "test":
                run_test(args.width, args.height, args.format, sock, args.fps)
            elif args.source.startswith("raw:"):
                run_raw(args.source[4:], args.width, args.height, args.format,
                        sock, args.fps)
            elif args.source.startswith("video:"):
                run_video(args.source[6:], args.width, args.height, args.format,
                          sock, args.fps)
            else:
                raise SystemExit(f"unknown --source: {args.source}")
        except KeyboardInterrupt:
            print("\n[*] interrupted")
            break
        except (ConnectionError, TimeoutError) as e:
            print(f"[*] connection lost: {e}; reconnecting", flush=True)
        finally:
            try:
                sock.close()
            except OSError:
                pass
        time.sleep(1.0)


if __name__ == "__main__":
    main()
