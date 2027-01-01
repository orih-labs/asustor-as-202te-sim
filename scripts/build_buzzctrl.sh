#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# build_buzzctrl.sh - build the AS-202TE buzzer tool (PC-speaker mechanism)
# as a static i386 musl binary using the Alpine userland toolchain.
#
# Output: out/buzzctrl/buzzctrl (static i386, copied into the CE image as
# /usr/sbin/buzzctrl).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${BUZZ_WORK:-/tmp/opencode/alpine-build}"
SIM="$ROOT/sim"
OUT="$ROOT/out/buzzctrl"

MINI="$ROOT/out/alpine/alpine-minirootfs-3.25.1-x86.tar.gz"
MINI_URL="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86/alpine-minirootfs-3.25.1-x86.tar.gz"
MINI_SHA="791a9ba30055c227a16aa05a0a21fc8c5c25c148861b0ce238c6082ca892d17e"

[ -x "$SIM/tools/qemu/root/usr/bin/qemu-i386" ] && [ -x "$SIM/tools/proot/root/usr/bin/proot" ] || {
    echo "missing sim/tools qemu-i386/proot; run scripts/install_tooling.sh" >&2
    exit 1
}

# Ensure the Alpine i386 build root exists with gcc + musl-dev.
if [ ! -x "$WORK/usr/bin/gcc" ]; then
    echo "== creating Alpine build root in $WORK =="
    mkdir -p "$WORK" "$(dirname "$MINI")"
    if [ ! -e "$MINI" ]; then
        echo "== fetching Alpine minirootfs =="
        curl -fsSL -o "$MINI" "$MINI_URL"
    fi
    echo "$MINI_SHA  $MINI" | sha256sum -c -
    echo "== extracting minirootfs =="
    tar -xzf "$MINI" -C "$WORK"
    cp /etc/resolv.conf "$WORK/etc/resolv.conf"
    printf 'https://dl-cdn.alpinelinux.org/alpine/v3.25/main\n' > "$WORK/etc/apk/repositories"
    QEMU_PATH="$SIM/tools/qemu/root/usr/bin/qemu-i386"
    echo "== apk add gcc musl-dev (inside Alpine rootfs) =="
    SIM_EXTRA_BINDS="$QEMU_PATH:/usr/bin/qemu-i386 /dev/null:/dev/null /dev/zero:/dev/zero /dev/urandom:/dev/urandom" \
        "$SIM/tools/sandbox.sh" "$WORK" /sbin/apk --root / --no-cache add gcc musl-dev 2>&1 | tail -5 || {
            echo "apk add failed (rc=$?)" >&2; exit 1; }
fi

cp "$ROOT/tools/buzzctrl/buzzctrl.c" "$WORK/buzzctrl.c"
QEMU_PATH="$SIM/tools/qemu/root/usr/bin/qemu-i386"
SIM_EXTRA_BINDS="$QEMU_PATH:/usr/bin/qemu-i386 /dev/null:/dev/null /dev/zero:/dev/zero /dev/urandom:/dev/urandom" \
    "$SIM/tools/sandbox.sh" "$WORK" /bin/sh -c '
        export PATH=/usr/libexec/gcc/i586-alpine-linux-musl/15.2.0:/usr/bin:/bin:/sbin:/usr/sbin
        gcc -static -O2 -Wall -L/usr/lib/gcc/i586-alpine-linux-musl/15.2.0 \
            -o /buzzctrl.static /buzzctrl.c
        echo gcc-rc=$?' | tail -1
chmod +x "$WORK/buzzctrl.static"
mkdir -p "$OUT"
cp "$WORK/buzzctrl.static" "$OUT/buzzctrl"

# selftest: run the usage path (ioperm is not emulated by qemu-user)
QEMU="$SIM/tools/qemu/root/usr/bin/qemu-i386"
USAGE="$("$QEMU" "$OUT/buzzctrl" 2>/dev/null || true)"
echo "$USAGE" | head -3
if echo "$USAGE" | grep -q "Events: poweron poweroff"; then
    echo "RESULT: PASS (buzzctrl static i386 built: $(stat -c %s "$OUT/buzzctrl") bytes)"
else
    echo "RESULT: FAIL (usage output missing)" >&2
    exit 1
fi
