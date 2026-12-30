#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Rebuilds sim/sysroot and sim/seed/shm from an official ASUSTOR firmware image.
# Usage: scripts/prepare_sysroot.sh /path/to/X86_3.5.9.RWM1.img
set -euo pipefail
IMG="${1:?usage: $0 /path/to/X86_3.5.9.RWM1.img}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EX="$ROOT/extracted"
mkdir -p "$EX"
# official image: 20-line shell header, then tar (kernel_skip=21 -> tail -n +21)
tail -n +21 "$IMG" | tar -xf - -C "$EX"
rm -rf "$EX/initramfs_root"; mkdir -p "$EX/initramfs_root"
(cd "$EX/initramfs_root" && xzcat ../initramfs | cpio -idm --no-absolute-filenames 2>/dev/null)
SYS="$ROOT/sim/sysroot"
rm -rf "$SYS"
cp -a "$EX/initramfs_root" "$SYS"
# libpam lives in lib64 inside the initramfs but fwupdate's loader searches usr/lib
cp -a "$SYS/lib64"/libpam.so* "$SYS/usr/lib/" 2>/dev/null || true
mkdir -p "$SYS/dev/shm" "$SYS/run/shm" "$SYS/proc" "$SYS/sys" "$SYS/tmp" "$SYS/mnt"
printf 'tmpfs /dev/shm tmpfs rw,nosuid,nodev 0 0\n' > "$SYS/proc/mounts"
# static host qemu-i386 is copied inside the rootfs so proot can chroot into it
if [ -x "$ROOT/sim/tools/qemu/root/usr/bin/qemu-i386" ]; then
  cp -f "$ROOT/sim/tools/qemu/root/usr/bin/qemu-i386" "$SYS/usr/bin/qemu-i386"
  chmod 755 "$SYS/usr/bin/qemu-i386"
fi
python3 "$ROOT/scripts/make_seed_shm.py" "$ROOT/sim/seed/shm"
cp -a "$ROOT/sim/seed/shm"/. "$SYS/dev/shm/" 2>/dev/null || true
chmod 444 "$SYS"/dev/shm/.nas.* 2>/dev/null || true
if [ -x "$ROOT/sim/tools/qemu/root/usr/bin/qemu-i386" ] && [ -x "$ROOT/sim/tools/proot/root/usr/bin/proot" ]; then
  "$ROOT/scripts/make_seed_shm.py" "$ROOT/sim/seed/shm" >/dev/null
  "$ROOT/sim/tools/sandbox.sh" "$SYS" /bin/busybox --install -s >/dev/null 2>&1 || true
fi
echo "OK: sysroot=$SYS"
