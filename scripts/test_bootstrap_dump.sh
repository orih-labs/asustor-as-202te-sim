#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# QEMU tests for the stage-1 bootstrap extra modes:
#   1) bootstrap=dumpflash  -> must report "no SPI-NOR MTD device found"
#      (QEMU has no CE5300 flash controller) and NOT kexec; the real dump
#      path (base64(gzip(/dev/mtd0)) between ___DUMP_BEGIN/END markers) is
#      only exercised on real hardware.
#   2) bootstrap=shell      -> interactive stage-1 shell marker.
#
# Prerequisites: scripts/build_bootstrap.sh, scripts/install_qemu_system.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOOT="${BOOTSTRAP_OUT:-$ROOT/out/bootstrap}"
QSYS="${QSYS_DIR:-$ROOT/sim/tools/qsys}"
QEMU="$QSYS/root/usr/bin/qemu-system-i386"
export LD_LIBRARY_PATH="$QSYS/root/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
for p in "$BOOT/bzImage" "$BOOT/initramfs.cpio.gz" "$QEMU"; do
    [ -e "$p" ] || { echo "missing prerequisite: $p" >&2; exit 1; }
done
WORK="${DUMP_WORK:-/tmp/opencode/as202te-bootstrap-dump}"
rm -rf "$WORK"; mkdir -p "$WORK"

run_case() {
    local name="$1" append="$2" marker="$3" forbid="$4" log="$5"
    set +e
    timeout 40 "$QEMU" \
        -L "$QSYS/root/usr/share/qemu" -m 1024 \
        -kernel "$BOOT/bzImage" -initrd "$BOOT/initramfs.cpio.gz" \
        -append "console=ttyS0,115200 $append" \
        -nographic -no-reboot -nic none -usb \
        -drive if=none,id=usbdisk,format=raw,file="$WORK/usb.img" \
        -device usb-storage,drive=usbdisk \
        > "$log" 2>&1
    local rc=$?
    set -e
    echo "qemu exit: $rc (124 = timeout/kill; 0/1 = poweroff as expected)"
    if grep -q "AS-202TE kexec USB bootstrap init" "$log" \
       && grep -q "$marker" "$log" \
       && ! grep -q "$forbid" "$log"; then
        echo "RESULT: PASS ($name)"
        grep -E "AS-202TE kexec|$marker|dumpflash" "$log" | tail -12
    else
        echo "RESULT: FAIL ($name; log: $log)" >&2
        tail -60 "$log" >&2
        exit 1
    fi
}

# boot USB with /boot files present: dumpflash/shell modes must NOT kexec.
truncate -s 32M "$WORK/usb.img"
mkdir -p "$WORK/root/boot"
echo "console=ttyS0,115200 kexec-stage2=SHOULD-NOT-RUN" > "$WORK/root/boot/cmdline"
echo dummy > "$WORK/root/boot/bzImage"
mke2fs -q -t ext4 -L BOOTUSB \
    -O ^64bit,^metadata_csum,^metadata_csum_seed,^orphan_file,^flex_bg,^mmp,^casefold \
    -d "$WORK/root" -F "$WORK/usb.img"

run_case "dumpflash (no MTD in QEMU)" "bootlabel=BOOTUSB bootstrap=dumpflash" \
    "no SPI-NOR MTD device found" "kexec load ok" "$WORK/dumpflash.log"
run_case "bootstrap shell mode" "bootlabel=BOOTUSB bootstrap=shell" \
    "bootstrap shell ready" "kexec load ok" "$WORK/shell.log"
