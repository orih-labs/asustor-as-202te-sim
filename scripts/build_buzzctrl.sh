#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# build_buzzctrl.sh - build the AS-202TE buzzer tool (PC-speaker mechanism)
# as a static i386 binary.
#
# Two build paths, in order of preference:
#   1. host gcc -m32 -static (needs gcc-multilib + libc6-dev-i386) - fast,
#      no sandbox; the result is a static i386 glibc binary (runs on the
#      Alpine x86 kernel unchanged, no dynamic loader needed).
#   2. Alpine musl toolchain inside an extracted Alpine rootfs via
#      qemu-i386 (needs scripts/install_tooling.sh) - yields the smaller
#      musl static binary.
#
# Output: out/buzzctrl/buzzctrl
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${BUZZ_WORK:-/tmp/opencode/alpine-build}"
SIM="$ROOT/sim"
OUT="$ROOT/out/buzzctrl"
SRC="$ROOT/tools/buzzctrl/buzzctrl.c"

MINI="$ROOT/out/alpine/alpine-minirootfs-3.25.1-x86.tar.gz"
MINI_URL="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86/alpine-minirootfs-3.25.1-x86.tar.gz"
MINI_SHA="791a9ba30055c227a16aa05a0a21fc8c5c25c148861b0ce238c6082ca892d17e"

mkdir -p "$OUT"

# ---- path 1: direct host gcc -m32 -static -------------------------------
if gcc -m32 -static -O2 -Wall -o "$OUT/buzzctrl" "$SRC" 2>/dev/null; then
    HOW="host gcc -m32 static (glibc)"
else
    # ---- path 2: Alpine musl static inside an extracted rootfs -----------
    QEMU="$SIM/tools/qemu/root/usr/bin/qemu-i386"
    [ -x "$QEMU" ] && [ -x "$SIM/tools/proot/root/usr/bin/proot" ] || {
        echo "neither host gcc -m32 (install gcc-multilib libc6-dev-i386)" >&2
        echo "nor sim/tools qemu/proot (run scripts/install_tooling.sh)" >&2
        exit 1
    }
    if [ ! -x "$WORK/usr/bin/gcc" ]; then
        echo "== creating Alpine build root in $WORK =="
        mkdir -p "$WORK" "$(dirname "$MINI")"
        if [ ! -e "$MINI" ]; then
            echo "== fetching Alpine minirootfs =="
            curl -fsSL -o "$MINI" "$MINI_URL"
        fi
        echo "$MINI_SHA  $MINI" | sha256sum -c -
        tar -xzf "$MINI" -C "$WORK"
        cp /etc/resolv.conf "$WORK/etc/resolv.conf"
        printf 'https://dl-cdn.alpinelinux.org/alpine/v3.25/main\n' > "$WORK/etc/apk/repositories"
        SIM_EXTRA_BINDS="$QEMU:/usr/bin/qemu-i386 /dev/null:/dev/null /dev/zero:/dev/zero /dev/urandom:/dev/urandom" \
            "$SIM/tools/sandbox.sh" "$WORK" /sbin/apk --root / --no-cache add gcc musl-dev >/dev/null
    fi
    cp "$SRC" "$WORK/buzzctrl.c"
    SIM_EXTRA_BINDS="$QEMU:/usr/bin/qemu-i386 /dev/null:/dev/null /dev/zero:/dev/zero /dev/urandom:/dev/urandom" \
        "$SIM/tools/sandbox.sh" "$WORK" /bin/sh -c '
            export PATH=/usr/libexec/gcc/i586-alpine-linux-musl/15.2.0:/usr/bin:/bin:/sbin:/usr/sbin
            gcc -static -O2 -Wall -L/usr/lib/gcc/i586-alpine-linux-musl/15.2.0 \
                -o /buzzctrl.static /buzzctrl.c
            echo gcc-rc=$?' | tail -1
    cp "$WORK/buzzctrl.static" "$OUT/buzzctrl"
    chmod +x "$OUT/buzzctrl"
    HOW="Alpine musl static"
fi

# ---- validation ---------------------------------------------------------
readelf -h "$OUT/buzzctrl" | grep -q 'Intel 80386' || {
    echo "RESULT: FAIL (not an i386 ELF)" >&2; exit 1; }
SZ=$(stat -c %s "$OUT/buzzctrl")

# run the usage path when a qemu-i386 is available (host i386 binary
# cannot exec directly on x86_64 without one)
QEMU="$SIM/tools/qemu/root/usr/bin/qemu-i386"
if [ -x "$QEMU" ]; then
    USAGE="$("$QEMU" "$OUT/buzzctrl" 2>/dev/null || true)"
    echo "$USAGE" | head -3
    echo "$USAGE" | grep -q "Events: poweron poweroff" || {
        echo "RESULT: FAIL (usage output missing)" >&2; exit 1; }
fi
echo "RESULT: PASS (buzzctrl static i386 built: ${SZ} bytes, ${HOW})"
