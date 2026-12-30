#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# L3 QEMU test of the USB kexec bootstrap:
#   1) boot the built bootstrap kernel + external initramfs in QEMU i386
#   2) let it scan a synthetic USB disk (ext4, label BOOTUSB) for /boot
#   3) kexec a second kernel (default: extracted official ADM 3.4.26 bzImage)
#      and a tiny stage-2 initramfs that prints a marker and powers off.
#
# Prerequisites:
#   scripts/build_bootstrap.sh
#   scripts/install_qemu_system.sh
#   extracted/bzImage from the official image
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOOT="${BOOTSTRAP_OUT:-$ROOT/out/bootstrap}"
QSYS="${QSYS_DIR:-$ROOT/sim/tools/qsys}"
KBL_SRC="${KBL_SRC:-$ROOT/third_party/asustor-kbl}"
if [ ! -d "$KBL_SRC" ] && [ -d /tmp/opencode/asustor-kbl ]; then KBL_SRC=/tmp/opencode/asustor-kbl; fi
STAGE2_BZ="${STAGE2_BZIMAGE:-$ROOT/extracted/bzImage}"
QEMU="$QSYS/root/usr/bin/qemu-system-i386"
export LD_LIBRARY_PATH="$QSYS/root/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
for p in "$BOOT/bzImage" "$BOOT/initramfs.cpio.gz" "$STAGE2_BZ" "$QEMU" "$KBL_SRC/usr/gen_init_cpio" "$KBL_SRC/kbl/busybox-i686"; do
    [ -e "$p" ] || { echo "missing prerequisite: $p" >&2; exit 1; }
done
WORK="${L3_WORK:-/tmp/opencode/as202te-l3}"
rm -rf "$WORK"; mkdir -p "$WORK/stage2" "$WORK/usbroot/boot"

cat > "$WORK/stage2/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox echo "=== KEXEC STAGE 2 OK ==="
/bin/busybox mount -t proc none /proc 2>/dev/null
/bin/busybox cat /proc/cmdline
/bin/busybox echo "=== STAGE 2 DONE ==="
/bin/busybox poweroff -f
INIT
chmod +x "$WORK/stage2/init"
cat > "$WORK/stage2.list" <<LIST
dir /bin 0755 0 0
dir /dev 0755 0 0
dir /proc 0755 0 0
nod /dev/console 0600 0 0 c 5 1
nod /dev/ttyS0 0600 0 0 c 4 64
file /bin/busybox $KBL_SRC/kbl/busybox-i686 0755 0 0
file /init $WORK/stage2/init 0755 0 0
LIST
"$KBL_SRC/usr/gen_init_cpio" "$WORK/stage2.list" | gzip -9 > "$WORK/stage2.cpio.gz"

cp "$STAGE2_BZ" "$WORK/usbroot/boot/bzImage"
cp "$WORK/stage2.cpio.gz" "$WORK/usbroot/boot/ramdisk"
echo "console=ttyS0,115200 kexec-stage2=OK" > "$WORK/usbroot/boot/cmdline"
truncate -s 64M "$WORK/usb.img"
mke2fs -q -t ext4 -L BOOTUSB \
    -O ^64bit,^metadata_csum,^metadata_csum_seed,^orphan_file,^flex_bg,^mmp,^casefold \
    -d "$WORK/usbroot" -F "$WORK/usb.img"

set +e
timeout "${L3_TIMEOUT:-45}" "$QEMU" \
    -L "$QSYS/root/usr/share/qemu" -m 1024 \
    -kernel "$BOOT/bzImage" -initrd "$BOOT/initramfs.cpio.gz" \
    -append "console=ttyS0,115200 bootlabel=BOOTUSB" \
    -nographic -no-reboot -nic none -usb \
    -drive if=none,id=usbdisk,format=raw,file="$WORK/usb.img" \
    -device usb-storage,drive=usbdisk \
    > "$WORK/qemu.log" 2>&1
rc=$?
set -e
echo "qemu exit: $rc (124 = timeout/kill as expected)"
if grep -q "AS-202TE kexec USB bootstrap init" "$WORK/qemu.log" \
   && grep -q "boot files found on /dev/sda" "$WORK/qemu.log" \
   && grep -q "kexec load ok, starting kernel" "$WORK/qemu.log" \
   && grep -q "=== KEXEC STAGE 2 OK ===" "$WORK/qemu.log" \
   && grep -q "kexec-stage2=OK" "$WORK/qemu.log"; then
    echo "RESULT: PASS (USB scan + kexec handoff to stage 2)"
    grep -E "AS-202TE kexec|boot files found|kexec load ok|KEXEC STAGE 2 OK|kexec-stage2=OK" "$WORK/qemu.log" | tail -20
else
    echo "RESULT: FAIL (log: $WORK/qemu.log)" >&2
    tail -80 "$WORK/qemu.log" >&2
    exit 1
fi
