#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds the freestanding i386 LD_PRELOAD shim emulating the MTD ioctls used by
# libmfh (MEMGETINFO / MEMERASE) on top of a regular file (/dev/mtd0).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/sim/mtdmock/fakemtd.c"
OUT="${1:-$ROOT/sim/mtdmock/libfakemtd.so}"
gcc -m32 -fPIC -fno-stack-protector -nostdlib -shared \
    -Wl,-soname,libfakemtd.so "$SRC" -o "$OUT"
echo "OK: $OUT"
