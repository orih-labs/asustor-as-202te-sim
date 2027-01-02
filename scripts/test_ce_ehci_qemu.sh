#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# test_ce_ehci_qemu.sh - boot the real Alpine 7.3.11 kernel in QEMU and
# load/unload the CE5300-patched ehci-hcd/ehci-pci modules built by
# scripts/build_ce_drivers.sh (out/ce-ehci), with an emulated EHCI PCI
# controller attached.
#
# QEMU's EHCI device is a generic EHCI 1.0 controller, not the CE5300 TDI
# core, so this validates that the patched modules link against the stock
# kernel's symbol CRCs, probe the PCI EHCI controller (reporting USB 2.0,
# not USB 0.0), and unload cleanly. The CE5300-specific quirk path itself
# still needs validation on the real AS-202TE hardware.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${CE_EHCI_TEST_WORK:-/tmp/opencode/ce-ehci-test}"
OUT="$ROOT/out/ce-ehci"
LTS_VER="7.3.11"
ALPINE_PKG="https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86"
QSYS="${QEMU_SYSTEM:-$ROOT/sim/tools/qsys/root/usr/bin/qemu-system-x86_64}"
QLIBS="$ROOT/sim/tools/qsys/root/usr/lib/x86_64-linux-gnu"
QSHARE="$ROOT/sim/tools/qsys/root/usr/share"

mkdir -p "$WORK"
cd "$WORK"
rm -rf initrd vmlinuz-lts

[ -x "$QSYS" ] || { echo "missing $QSYS; run scripts/install_qemu_system.sh" >&2; exit 1; }
for m in ehci-hcd ehci-pci; do
    [ -f "$OUT/$m.ko" ] || { echo "missing $OUT/$m.ko; run scripts/build_ce_drivers.sh" >&2; exit 1; }
done

if [ ! -e vmlinuz-lts ]; then
    echo "== fetching Alpine linux-lts kernel =="
    curl -fsSL -o linux-lts.apk "$ALPINE_PKG/linux-lts-${LTS_VER}-r0.apk"
    python3 - <<'PY'
import tarfile
t = tarfile.open('linux-lts.apk')
want = ('boot/vmlinuz-lts', 'usbcore.ko.gz', 'usb-common.ko.gz')
for x in t.getmembers():
    if any(x.name.endswith(w) for w in want):
        if x.name.endswith('boot/vmlinuz-lts'):
            t.extract(x, '.')
        else:
            t.extract(x, '.')
PY
    [ -e vmlinuz-lts ] || cp boot/vmlinuz-lts vmlinuz-lts
fi
# Use exact paths: a `*usb-common.ko.gz` glob also matches the unrelated
# drivers/media/usb/dvb-usb/dvb-usb-dibusb-common.ko.gz module.
KMODDIR="lib/modules/${LTS_VER}-0-lts/kernel/drivers/usb"
USBCORE="$KMODDIR/core/usbcore.ko.gz"
USBCOMMON="$KMODDIR/common/usb-common.ko.gz"
[ -f "$USBCORE" ] && [ -f "$USBCOMMON" ] || {
    echo "missing usbcore/usb-common modules in linux-lts apk" >&2; exit 1
}

echo "== assembling test initramfs =="
mkdir -p initrd/bin initrd/m initrd/dev initrd/proc initrd/sys
BUSYBOX="$WORK/busybox"
if [ ! -e "$BUSYBOX" ]; then
    curl -fsSL -o busybox.apk "$ALPINE_PKG/busybox-static-1.38.0-r13.apk"
    python3 - <<'PY'
import tarfile
t = tarfile.open('busybox.apk')
m = [x for x in t.getmembers()
     if x.name.endswith('bin/busybox.static') or x.name.endswith('bin/busybox')][0]
t.extract(m, '.')
PY
    cp bin/busybox* "$BUSYBOX"
fi
cp "$BUSYBOX" initrd/bin/
gunzip -c "$USBCORE" > initrd/m/usbcore.ko
gunzip -c "$USBCOMMON" > initrd/m/usb-common.ko
cp "$OUT/ehci-hcd.ko" "$OUT/ehci-pci.ko" initrd/m/

cat > initrd/init <<'INIT'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /sys /dev
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sys /sys
/bin/busybox mount -t devtmpfs devtmpfs /dev 2>/dev/null
echo "___EHCI-TEST-BEGIN___"
load() {
    if /bin/busybox insmod "/m/$1.ko"; then
        echo "___$2-LOADED___"
    else
        echo "___$2-FAIL___"
        /bin/busybox ls -l "/m/$1.ko"
        /bin/busybox dmesg | /bin/busybox tail -n 6
    fi
}
load usb-common USBCOMMON
load usbcore USBCORE
load ehci-hcd EHCICD
load ehci-pci EHCIPCI
echo "== ehci pci devices =="
/bin/busybox ls /sys/bus/pci/drivers/ehci-pci/ 2>&1
echo "== dmesg =="
/bin/busybox dmesg | /bin/busybox grep -iE 'ehci|USB [0-9]'
/bin/busybox rmmod ehci-pci && echo "___EHCIPCI-RMMOD-OK___" || echo "___EHCIPCI-RMMOD-FAIL___"
/bin/busybox rmmod ehci-hcd && echo "___EHCICD-RMMOD-OK___" || echo "___EHCICD-RMMOD-FAIL___"
/bin/busybox rmmod usbcore && /bin/busybox rmmod usb-common && echo "___USB-RMMOD-OK___" || echo "___USB-RMMOD-FAIL___"
echo "___EHCI-TEST-END___"
/bin/busybox poweroff -f
INIT
chmod +x initrd/init
(cd initrd && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 > ../initrd.cpio.gz)

echo "== booting Alpine ${LTS_VER}-0-lts with USB EHCI in QEMU =="
export LD_LIBRARY_PATH="$QLIBS${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
set +e
timeout 150 "$QSYS" -L "$QSHARE/qemu" -L "$QSHARE/seabios" \
    -m 512 -kernel vmlinuz-lts -initrd initrd.cpio.gz \
    -append "console=ttyS0" -nographic -no-reboot -nic none \
    -device usb-ehci 2>&1 | tee qemu.log | grep -aE '___|ehci|USB [0-9]|insmod|module|usb-common|usbcore|disagrees|version magic|invalid module'
set -e

ok=1
for m in ___USBCOMMON-LOADED___ ___USBCORE-LOADED___ \
         ___EHCICD-LOADED___ ___EHCIPCI-LOADED___ \
         ___EHCIPCI-RMMOD-OK___ ___EHCICD-RMMOD-OK___ \
         ___EHCI-TEST-END___; do
    grep -aq "$m" qemu.log || { echo "missing: $m" >&2; ok=0; }
done
grep -aq 'USB 2\.0 started' qemu.log || {
    echo "EHCI controller did not report USB 2.0 started" >&2; ok=0;
}
if grep -aq 'USB 0\.0 started' qemu.log; then
    echo "unexpected USB 0.0 (broken SBRN) report" >&2; ok=0
fi
if grep -aqE 'ehci-pci [0-9a-f:.]+: .*(fail|error)|ehci-pci.*cannot setup' qemu.log; then
    echo "EHCI probe failure in log" >&2; ok=0
fi
if [ "$ok" = 1 ]; then
    echo "RESULT: PASS (CE5300-patched ehci-hcd/ehci-pci load, bind USB EHCI and unload on ${LTS_VER}-0-lts)"
    exit 0
fi
echo "RESULT: FAIL" >&2
exit 1
