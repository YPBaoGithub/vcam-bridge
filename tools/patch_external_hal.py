#!/usr/bin/env python3
"""Patch the vendor external camera HAL for VCam Bridge.

This script modifies a copy of YOUR OWN device's
/vendor/lib64/camera.device-external-impl.so so the external camera provider
exposes camera id 102 as a front camera that apps are allowed to use:

  file offset 0x4ccc0 : mov w8, #2  (LENS_FACING_EXTERNAL) -> mov w8, #0
                        (LENS_FACING_FRONT)      0x52800048 -> 0x52800008
  file offset 0x4c7c0 : mov w8, #4  (INFO_SUPPORTED_HARDWARE_LEVEL_EXTERNAL)
                        -> mov w8, #0 (LIMITED)  0x52800088 -> 0x52800008

Tested build (Xiaomi 23117RK66C / "manet", Android 16, arm64):
    size   603832 bytes
    sha256 658F0F6D8BBA40375A42616EEA657F64D62816C3086765DA2473E423B0B1D1D2
Resulting sha256:
    75B84C6003669A3C6A426D387A8A20856C982341C81D612D33B5F1A74E38EDB7

The vendor library is proprietary and is NOT distributed with VCam Bridge.
Extract it from your own device, for example:

    adb shell su -c 'cp /vendor/lib64/camera.device-external-impl.so /data/local/tmp/'
    adb pull /data/local/tmp/camera.device-external-impl.so

These offsets are specific to the tested HAL build.  The script verifies the
instruction words and refuses to patch an unknown build.
"""
import hashlib
import struct
import sys
from pathlib import Path

EXPECTED_SIZE = 603832
EXPECTED_SHA256 = "658f0f6d8bba40375a42616eea657f64d62816c3086765da2473e423b0b1d1d2"
OUTPUT_SHA256 = "75b84c6003669a3c6a426d387a8a20856c982341c81d612d33b5f1a74e38edb7"

FACING_OFF = 0x4CCC0
FACING_OLD = 0x52800048    # mov w8, #2
FACING_NEW = 0x52800008    # mov w8, #0

HWLEVEL_OFF = 0x4C7C0
HWLEVEL_OLD = 0x52800088   # mov w8, #4
HWLEVEL_NEW = 0x52800008   # mov w8, #0


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: python patch_external_hal.py <original_camera.device-external-impl.so> <output.so>")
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
        print("[!] continuing only if the expected instruction words are present")
    else:
        print(f"[*] sha256 OK: {digest}")

    facing = struct.unpack_from("<I", data, FACING_OFF)[0]
    if facing != FACING_OLD:
        print(f"[x] word at 0x{FACING_OFF:x} is 0x{facing:08x}, expected 0x{FACING_OLD:08x}")
        return 1
    hwlevel = struct.unpack_from("<I", data, HWLEVEL_OFF)[0]
    if hwlevel != HWLEVEL_OLD:
        print(f"[x] word at 0x{HWLEVEL_OFF:x} is 0x{hwlevel:08x}, expected 0x{HWLEVEL_OLD:08x}")
        return 1

    struct.pack_into("<I", data, FACING_OFF, FACING_NEW)
    struct.pack_into("<I", data, HWLEVEL_OFF, HWLEVEL_NEW)
    dst.write_bytes(data)

    out_digest = sha256(data)
    print(f"[+] wrote {dst} ({len(data)} bytes, sha256 {out_digest})")
    if out_digest == OUTPUT_SHA256:
        print("[+] output matches the tested build")
    else:
        print("[i] input was not the tested build, so output hash differs (expected if ported)")
    print("[i] do not commit this vendor file or redistribute it")
    return 0


if __name__ == "__main__":
    sys.exit(main())
