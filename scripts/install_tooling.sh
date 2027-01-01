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
# Ubuntu's proot 5.4.0 exits with status 182 in this sandbox (reproduced
# locally with the 26.04 package); pin the working Debian trixie 5.1.0
# build and its libtalloc2 instead.
PROOT_URL="http://deb.debian.org/debian/pool/main/p/proot/proot_5.1.0-1.3+b1_amd64.deb"
PROOT_SHA="7ca9260edf1ca6666f9b33e1da551638055934d673117acd135ff5367f420744"
TALLOC_URL="http://deb.debian.org/debian-security/pool/updates/main/s/samba/libtalloc2_2.6.0+samba4.22.11+dfsg-0+deb13u3_amd64.deb"
TALLOC_SHA="b9d4d01ff95dedc49c9b41d394da4b81757593044be2d50011ac1f56fde7b390"
curl -fsSL -o proot.deb "$PROOT_URL"
echo "$PROOT_SHA  proot.deb" | sha256sum -c -
curl -fsSL -o libtalloc2.deb "$TALLOC_URL"
echo "$TALLOC_SHA  libtalloc2.deb" | sha256sum -c -
dpkg-deb -x proot.deb root
dpkg-deb -x libtalloc2.deb root
rm -f proot.deb libtalloc2.deb
echo "OK: qemu=$DEST/qemu/root/usr/bin/qemu-i386 proot=$DEST/proot/root/usr/bin/proot"
