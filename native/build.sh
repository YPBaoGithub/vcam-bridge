#!/usr/bin/env bash
# Build vcam_writer with the Android NDK.
# Usage: ./build.sh [abi] [api]      (abi: arm64-v8a | armeabi-v7a | x86_64)
set -euo pipefail

ABI="${1:-arm64-v8a}"
API="${2:-30}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [ -z "$NDK" ]; then
  SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
  if [ -d "$SDK/ndk" ]; then
    NDK="$(ls -d "$SDK"/ndk/* 2>/dev/null | sort -V | tail -n1)"
  fi
fi
if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
  echo "NDK not found; set ANDROID_NDK_HOME" >&2
  exit 1
fi

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) HOST=windows-x86_64 ;;
  Darwin)               HOST=darwin-x86_64 ;;
  *)                    HOST=linux-x86_64 ;;
esac

case "$ABI" in
  arm64-v8a)   TRIPLE=aarch64-linux-android ;;
  armeabi-v7a) TRIPLE=armv7a-linux-androideabi ;;
  x86_64)      TRIPLE=x86_64-linux-android ;;
  *) echo "bad ABI: $ABI" >&2; exit 1 ;;
esac

BIN="$NDK/toolchains/llvm/prebuilt/$HOST/bin"
CC="$BIN/${TRIPLE}${API}-clang"
[ -x "$CC" ] || CC="$CC.cmd"
if [ ! -e "$CC" ]; then
  echo "clang wrapper not found: $CC" >&2
  exit 1
fi

OUTDIR="$HERE/build/$ABI"
mkdir -p "$OUTDIR"
OUT="$OUTDIR/vcam_writer"

echo "[*] NDK = $NDK"
echo "[*] CC  = $CC"
echo "[*] OUT = $OUT"

"$CC" -O2 -Wall -Wextra -o "$OUT" "$HERE/vcam_writer.c"
if [ -x "$BIN/llvm-strip" ]; then "$BIN/llvm-strip" "$OUT" || true; fi
ls -l "$OUT"
