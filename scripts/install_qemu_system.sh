#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Fetches qemu-system-i386 (x86_64 host binary) and its runtime libraries into
# sim/tools/qsys without root, using apt-get download + dpkg-deb -x.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/sim/tools/qsys"
mkdir -p "$DEST"
cd "$DEST"
apt-get download \
    qemu-system-x86 qemu-system-common qemu-system-data seabios ipxe-qemu \
    libcapstone5 libpmem1 libfdt1 librdmacm1t64 libibverbs1 \
    libvdeplug2t64 libaio1t64 liburing2 \
    libndctl6 libdaxctl1 libnl-route-3-200
for f in *.deb; do dpkg-deb -x "$f" root; done
rm -f *.deb
cp -a root/usr/share/seabios/. root/usr/share/qemu/
LD_LIBRARY_PATH="$DEST/root/usr/lib/x86_64-linux-gnu" \
    "$DEST/root/usr/bin/qemu-system-i386" --version
echo "OK: qemu-system-i386=$DEST/root/usr/bin/qemu-system-i386"
