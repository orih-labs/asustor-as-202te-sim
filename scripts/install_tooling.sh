#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Fetches qemu-user (static i386 emulator) and proot into sim/tools without root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/sim/tools"
mkdir -p "$DEST/qemu" "$DEST/proot"
cd "$DEST/qemu"
# Ubuntu's qemu-user is a dynamically linked x86_64 binary (needs
# libglib-2.0/libc from the host) and cannot execute inside the i386 rootfs
# chroot used by sandbox.sh. Fetch the static-pie qemu-i386 from the pinned
# Debian trixie package instead (URL + sha256 fixed).
QEMU_URL="http://deb.debian.org/debian/pool/main/q/qemu/qemu-user_10.0.13+ds-0+deb13u1_amd64.deb"
QEMU_SHA="ca6ede739327a20ae5a3498230c8a3a9a072c586e131bc6bcc1201eb1725e336"
curl -fsSL -o qemu-user.deb "$QEMU_URL"
echo "$QEMU_SHA  qemu-user.deb" | sha256sum -c -
dpkg-deb -x qemu-user.deb root
rm -f qemu-user.deb
cd "$DEST/proot"
apt-get download proot libtalloc2
dpkg-deb -x proot_*.deb root
dpkg-deb -x libtalloc2_*.deb root
rm -f proot_*.deb libtalloc2_*.deb
echo "OK: qemu=$DEST/qemu/root/usr/bin/qemu-i386 proot=$DEST/proot/root/usr/bin/proot"
