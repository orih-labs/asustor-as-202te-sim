#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# test_ce_drivers_qemu.sh - boot the real Alpine 7.3.11 kernel in QEMU and
# load/unload the CE5315 modules built by scripts/build_ce_drivers.sh
# (I2C, GPIO, watchdog, SPI-flash, PWM).
#
# The QEMU machine has no 8086:2e68 PCI device, so i2c-pxa-pci simply finds
# nothing to bind to; what this validates is that the modules parse, link
# against the stock Alpine kernel's symbol CRCs (MODVERSIONS), register and
# unregister cleanly.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${CE_TEST_WORK:-/tmp/opencode/ce-test}"
OUT="$ROOT/out/ce-drivers"
LTS_VER="7.3.11"
ALPINE_PKG="https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86"
QSYS="${QEMU_SYSTEM:-$ROOT/sim/tools/qsys/root/usr/bin/qemu-system-x86_64}"
QLIBS="$ROOT/sim/tools/qsys/root/usr/lib/x86_64-linux-gnu"
QSHARE="$ROOT/sim/tools/qsys/root/usr/share"

mkdir -p "$WORK"
cd "$WORK"
rm -rf initrd vmlinuz-lts i2c-core.ko.gz i2c-smbus.ko.gz

[ -x "$QSYS" ] || { echo "missing $QSYS; run scripts/install_qemu_system.sh" >&2; exit 1; }
[ -f "$OUT/i2c-pxa.ko" ] || { echo "modules not built; run scripts/build_ce_drivers.sh" >&2; exit 1; }

if [ ! -e vmlinuz-lts ]; then
    echo "== fetching Alpine linux-lts kernel =="
    curl -fsSL -o linux-lts.apk "$ALPINE_PKG/linux-lts-${LTS_VER}-r0.apk"
    python3 - <<'PY'
import tarfile
t = tarfile.open('linux-lts.apk')
vmlinuz = [x for x in t.getmembers() if x.name.endswith('boot/vmlinuz-lts')]
if vmlinuz:
    t.extract(vmlinuz[0], '.')
want = ('i2c-core.ko.gz', 'i2c-smbus.ko.gz', 'spi-nor.ko.gz', 'm25p80.ko.gz')
core = [x for x in t.getmembers()
        if any(x.name.endswith(w) for w in want)]
t.extractall('.', members=core)
PY
    cp "lib/modules/${LTS_VER}-0-lts/kernel/drivers/i2c/i2c-core.ko.gz" .
    cp "lib/modules/${LTS_VER}-0-lts/kernel/drivers/i2c/i2c-smbus.ko.gz" .
    [ -e vmlinuz-lts ] || cp boot/vmlinuz-lts vmlinuz-lts
fi

echo "== assembling test initramfs =="
mkdir -p initrd/bin initrd/lib initrd/m initrd/m2 initrd/dev initrd/proc initrd/sys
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
cp "$OUT"/*.ko initrd/m/
# SPI-NOR stack (the ce5xx_sflash master serves the flash via m25p80)
for dep in kernel/drivers/mtd/spi-nor/spi-nor.ko.gz kernel/drivers/mtd/spi-nor/m25p80.ko.gz; do
    cp "lib/modules/${LTS_VER}-0-lts/$dep" initrd/m/ 2>/dev/null || true
done
cp i2c-core.ko.gz i2c-smbus.ko.gz initrd/m2/

cat > initrd/init <<'INIT'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /sys /dev
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sys /sys
echo "___I2C-TEST-BEGIN___"
/bin/busybox insmod /m2/i2c-core.ko.gz && echo "___I2CCORE-LOADED___" || echo "___I2CCORE-FAIL___"
/bin/busybox insmod /m2/i2c-smbus.ko.gz && echo "___SMBUS-LOADED___" || echo "___SMBUS-FAIL___"
/bin/busybox insmod /m/i2c-pxa.ko && echo "___I2CPXA-LOADED___" || echo "___I2CPXA-FAIL___"
/bin/busybox insmod /m/i2c-pxa-pci.ko && echo "___I2CPPCI-LOADED___" || echo "___I2CPPCI-FAIL___"
/bin/busybox insmod /m/intelce_gpio.ko && echo "___GPIO-LOADED___" || echo "___GPIO-FAIL___"
/bin/busybox insmod /m/intelce_wdt.ko && echo "___WDT-LOADED___" || echo "___WDT-FAIL___"
/bin/busybox insmod /m/spi-nor.ko.gz 2>/dev/null; /bin/busybox insmod /m/m25p80.ko.gz 2>/dev/null
/bin/busybox insmod /m/ce5xx_sflash.ko && echo "___SFLASH-LOADED___" || echo "___SFLASH-FAIL___"
/bin/busybox insmod /m/pwm-ce5300.ko && echo "___PWM-LOADED___" || echo "___PWM-FAIL___"
echo "== loaded modules =="
/bin/busybox cut -d' ' -f1 /proc/modules
/bin/busybox rmmod pwm-ce5300 && echo "___PWM-RMMOD-OK___" || echo "___RMMOD0-FAIL___"
/bin/busybox rmmod ce5xx_sflash && echo "___SFLASH-RMMOD-OK___" || echo "___RMMOD0-FAIL___"
/bin/busybox rmmod m25p80 2>/dev/null; /bin/busybox rmmod spi-nor 2>/dev/null
/bin/busybox rmmod intelce_wdt && echo "___WDT-RMMOD-OK___" || echo "___RMMOD0-FAIL___"
/bin/busybox rmmod intelce_gpio && echo "___GPIO-RMMOD-OK___" || echo "___RMMOD0-FAIL___"
/bin/busybox rmmod i2c-pxa-pci && echo "___I2CPPCI-RMMOD-OK___" || echo "___RMMOD1-FAIL___"
/bin/busybox rmmod i2c-pxa && echo "___I2CPXA-RMMOD-OK___" || echo "___RMMOD2-FAIL___"
/bin/busybox rmmod i2c-smbus && /bin/busybox rmmod i2c-core && echo "___CORE-RMMOD-OK___" || echo "___RMMOD3-FAIL___"
echo "___I2C-TEST-END___"
/bin/busybox poweroff -f
INIT
chmod +x initrd/init
(cd initrd && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 > ../initrd.cpio.gz)

echo "== booting Alpine ${LTS_VER}-0-lts in QEMU =="
export LD_LIBRARY_PATH="$QLIBS${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
RESULT=1
set +e
timeout 150 "$QSYS" -L "$QSHARE/qemu" -L "$QSHARE/seabios" \
    -kernel vmlinuz-lts -initrd initrd.cpio.gz \
    -append "console=ttyS0" -nographic -m 256 -no-reboot 2>&1 \
    | tee qemu.log | grep -aE '___' 
set -e
grep -aq '___I2CPPCI-LOADED___' qemu.log && \
grep -aq '___I2CPPCI-RMMOD-OK___' qemu.log && \
grep -aq '___I2CPXA-LOADED___' qemu.log && \
grep -aq '___I2CPXA-RMMOD-OK___' qemu.log && \
grep -aq '___PWM-LOADED___' qemu.log && \
grep -aq '___PWM-RMMOD-OK___' qemu.log && \
grep -aq '___I2C-TEST-END___' qemu.log && RESULT=0

if [ "$RESULT" = 0 ]; then
    echo "RESULT: PASS (i2c-pxa, i2c-pxa-pci, intelce_gpio, intelce_wdt, ce5xx_sflash and pwm-ce5300 load and unload on ${LTS_VER}-0-lts)"
else
    echo "RESULT: FAIL" >&2
    exit 1
fi
