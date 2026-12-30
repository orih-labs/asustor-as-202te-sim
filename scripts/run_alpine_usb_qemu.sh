#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Boot the generated Alpine USB image in QEMU via the stage-1 USB bootstrap.
# Interactive serial console (login root / root).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOOT="${BOOTSTRAP_OUT:-$ROOT/out/bootstrap}"
IMG="${ALPINE_USB_IMG:-$ROOT/out/alpine-usb/alpine-usb.img}"
QSYS="${QSYS_DIR:-$ROOT/sim/tools/qsys}"
QEMU="$QSYS/root/usr/bin/qemu-system-i386"
export LD_LIBRARY_PATH="$QSYS/root/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
for p in "$BOOT/bzImage" "$BOOT/initramfs.cpio.gz" "$IMG" "$QEMU"; do
    [ -e "$p" ] || { echo "missing: $p" >&2; exit 1; }
done
exec "$QEMU" \
    -L "$QSYS/root/usr/share/qemu" -m "${QEMU_MEM:-1024}" \
    -kernel "$BOOT/bzImage" -initrd "$BOOT/initramfs.cpio.gz" \
    -append "console=ttyS0,115200 bootlabel=ALPINEUSB" \
    -nographic -no-reboot -nic "${QEMU_NIC:-none}" \
    -drive if=none,id=usbdisk,format=raw,file="$IMG" \
    -device usb-ehci,id=ehci -device usb-storage,bus=ehci.0,drive=usbdisk \
    "$@"
