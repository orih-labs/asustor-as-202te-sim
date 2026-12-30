#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Fetches qemu-user (static i386 emulator) and proot into sim/tools without root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/sim/tools"
mkdir -p "$DEST/qemu" "$DEST/proot"
cd "$DEST/qemu"
apt-get download qemu-user
dpkg-deb -x qemu-user_*.deb root
rm -f qemu-user_*.deb
cd "$DEST/proot"
apt-get download proot libtalloc2
dpkg-deb -x proot_*.deb root
dpkg-deb -x libtalloc2_*.deb root
rm -f proot_*.deb libtalloc2_*.deb
echo "OK: qemu=$DEST/qemu/root/usr/bin/qemu-i386 proot=$DEST/proot/root/usr/bin/proot"
