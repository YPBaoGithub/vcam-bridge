#!/usr/bin/env python3
"""Patch an AOSP GKI v4l2loopback.ko for VCam Bridge.

VCam Bridge needs two modifications that are not in upstream v4l2loopback:

  1. MJPEG sizeimage / depth
     The AOSP GKI build's MJPEG format entry has depth 0x20, so for 640x480
     VIDIOC_G_FMT reports sizeimage = 640*480*4 = 1,228,800.  The bridge
     transports JPEG frames that fit in 640*480*2 = 614,400 bytes, and the
     external camera HAL allocates according to sizeimage.  Set the MJPEG
     entry depth to 0x10 (0x813c: 0x20 -> 0x10) so sizeimage is 614,400.

  2. VIDIOC_DQBUF MAPPED check
     Upstream rejects DQBUF with EFAULT when the buffer is not MAPPED and
     has no user-provided backing buffer.  The bridge's producer runs in a
     different process and hands buffers to the camera HAL, so bypass the
     return path at file offset 0x6080: tbnz -> b (0x37000889 -> 0x14000044).

The offsets and instruction words below are for the tested AOSP GKI 6.1
prebuilt v4l2loopback.ko:
    size   763192 bytes
    sha256 39C12305654E4898FEA4E8CDCB897A719EF1D8A80D9450504223808242B28D68
Resulting sha256:
    DECDCF196F0FAFF2BDCFA7801E9A533E8677C2DFCA6E2F32ED4E78A0706033F9

If your module differs, the script refuses to patch unless the expected
instruction bytes are present.  Porting to another build requires locating
the same code in a disassembler.

v4l2loopback itself is GPL-2.0; this script is part of VCam Bridge (MIT).
Only patch modules you obtained legally for your own device.
"""
import hashlib
import struct
import sys
from pathlib import Path

EXPECTED_SIZE = 763192
EXPECTED_SHA256 = "39c12305654e4898fea4e8cdcb897a719ef1d8a80d9450504223808242b28d68"
OUTPUT_SHA256 = "decdcf196f0faff2bdcfa7801e9a533e8677c2dfca6e2f32ed4e78a0706033f9"

FORMAT_OFF = 0x8138        # b"MJPG" in the formats[] table
DEPTH_OFF = 0x813C         # depth byte; 0x20 -> 0x10
DEPTH_OLD = 0x20
DEPTH_NEW = 0x10
BRANCH_OFF = 0x6080        # tbnz / b instruction
BRANCH_OLD = 0x37000889    # tbnz w8, #24, <error path> (or similar)
BRANCH_NEW = 0x14000044    # b #0x110 -> the success path


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: python patch_v4l2loopback.py <original_v4l2loopback.ko> <output.ko>")
        return 2

    src = Path(sys.argv[1])
    dst = Path(sys.argv[2])
    data = bytearray(src.read_bytes())

    if len(data) != EXPECTED_SIZE:
        print(f"[!] size is {len(data)}, expected {EXPECTED_SIZE} for the tested build")
    else:
        print(f"[*] size OK: {len(data)}")

    digest = sha256(data)
    if digest != EXPECTED_SHA256:
        print(f"[!] sha256 is {digest}")
        print(f"[!] expected {EXPECTED_SHA256} for the tested build")
        print("[!] continuing only if the expected instruction bytes are present")
    else:
        print(f"[*] sha256 OK: {digest}")

    if data[FORMAT_OFF:FORMAT_OFF + 4] != b"MJPG":
        print(f"[x] no 'MJPG' at 0x{FORMAT_OFF:x}; refusing to patch this module")
        return 1
    if data[DEPTH_OFF] != DEPTH_OLD:
        print(f"[x] byte at 0x{DEPTH_OFF:x} is 0x{data[DEPTH_OFF]:02x}, expected 0x{DEPTH_OLD:02x}")
        return 1
    old_word = struct.unpack_from("<I", data, BRANCH_OFF)[0]
    if old_word != BRANCH_OLD:
        print(f"[x] word at 0x{BRANCH_OFF:x} is 0x{old_word:08x}, expected 0x{BRANCH_OLD:08x}")
        return 1

    data[DEPTH_OFF] = DEPTH_NEW
    struct.pack_into("<I", data, BRANCH_OFF, BRANCH_NEW)
    dst.write_bytes(data)

    out_digest = sha256(data)
    print(f"[+] wrote {dst} ({len(data)} bytes, sha256 {out_digest})")
    if out_digest == OUTPUT_SHA256:
        print("[+] output matches the tested build")
    else:
        print("[i] input was not the tested build, so output hash differs (expected if ported)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
