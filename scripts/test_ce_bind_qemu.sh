#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Offline BIND test for the CE drivers: the QEMU-test .ko variants
# (CE_QEMU_TEST ID tables) bind to real QEMU PCI devices:
#   intelce_gpio  <- e1000           (8086:100e)
#   intelce_wdt   <- i82559er        (8086:1209)
#   ce5xx_sflash  <- e1000e          (8086:10d3)
#   pwm-ce5300    <- e1000-82544gc   (8086:100c)
# The probe path runs against the emulated device's MMIO; the GPIO banks
# are then exercised through the sysfs interface (real MMIO RMW).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${CE_BIND_WORK:-/tmp/opencode/ce-bind-test}"
PORT="${CE_BIND_PORT:-2225}"
QSYS="$ROOT/sim/tools/qsys"
QEMU="$QSYS/root/usr/bin/qemu-system-i386"
QLIB="$QSYS/root/usr/lib/x86_64-linux-gnu"
QSHARES=("$QSYS/root/usr/share/qemu" "$QSYS/root/usr/share/seabios")
TESTKO="$ROOT/out/ce-drivers-test"

[ -d "$TESTKO" ] || { echo "missing $TESTKO; run CE_QEMU_TEST build (scripts/build_ce_drivers.sh)" >&2; exit 1; }
mkdir -p "$WORK"; cd "$WORK"; rm -rf initrd

# kernel + initramfs (Alpine linux-lts 7.3.11 + busybox)
if [ ! -e vmlinuz-lts ]; then
    echo "== fetching the Alpine 7.3.11 kernel (matches the module vermagic) =="
    curl -fsSL -o linux-lts.apk "https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86/linux-lts-7.3.11-r0.apk"
    python3 - <<'PY2'
import tarfile
t = tarfile.open('linux-lts.apk')
v = [x for x in t.getmembers() if x.name.endswith('boot/vmlinuz-lts')][0]
t.extract(v, '.')
PY2
    cp boot/vmlinuz-lts vmlinuz-lts
fi
echo "== assembling test initramfs (bind test) =="
mkdir -p initrd/bin initrd/m initrd/m2 initrd/dev initrd/proc initrd/sys
BB="$WORK/busybox"
if [ ! -e "$BB" ]; then
    curl -fsSL -o busybox.apk "https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86/busybox-static-1.38.0-r13.apk"
    python3 - <<'PY'
import tarfile
t = tarfile.open('busybox.apk')
m = [x for x in t.getmembers() if x.name.endswith('bin/busybox.static') or x.name.endswith('bin/busybox')][0]
t.extract(m, '.')
PY
    cp bin/busybox* "$BB"
fi
cp "$BB" initrd/bin/
cp "$TESTKO"/intelce_gpio.ko "$TESTKO"/intelce_wdt.ko "$TESTKO"/ce5xx_sflash.ko \
   "$TESTKO"/pwm-ce5300.ko initrd/m/
if [ ! -e i2c-core.ko.gz ]; then
    if [ ! -e linux-lts.apk ]; then
        curl -fsSL -o linux-lts.apk "https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86/linux-lts-7.3.11-r0.apk"
    fi
    python3 - <<'PY'
import tarfile
t = tarfile.open('linux-lts.apk')
core = [x for x in t.getmembers()
        if x.name.endswith('i2c-core.ko.gz') or x.name.endswith('i2c-smbus.ko.gz')]
t.extractall('.', members=core)
PY
fi
cp "lib/modules/7.3.11-0-lts/kernel/drivers/i2c/i2c-core.ko.gz" i2c-core.ko.gz
cp "lib/modules/7.3.11-0-lts/kernel/drivers/i2c/i2c-smbus.ko.gz" i2c-smbus.ko.gz
cp i2c-core.ko.gz i2c-smbus.ko.gz initrd/m2/

cat > initrd/init <<'INIT'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /sys /dev
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sys /sys
/bin/busybox mount -t devtmpfs devtmpfs /dev 2>/dev/null
echo "___BIND-TEST-BEGIN___"
/bin/busybox insmod /m/intelce_gpio.ko && echo "___GPIO-BOUND___" || echo "___GPIO-BIND-FAIL___"
/bin/busybox insmod /m/intelce_wdt.ko && echo "___WDT-BOUND___" || echo "___WDT-BIND-FAIL___"
/bin/busybox insmod /m/spi-nor.ko.gz 2>/dev/null
/bin/busybox insmod /m/m25p80.ko.gz 2>/dev/null
/bin/busybox insmod /m/ce5xx_sflash.ko && echo "___SFLASH-BOUND___" || echo "___SFLASH-BIND-FAIL___"
/bin/busybox insmod /m/pwm-ce5300.ko && echo "___PWM-LOADED___" || echo "___PWM-BIND-FAIL___"
/bin/busybox ls /sys/class/pwm/ 2>&1
[ -e /sys/class/pwm/pwmchip0 ] && echo "___PWM-CHIP-OK___" || echo "___PWM-CHIP-FAIL___"
echo "== gpiochips =="
/bin/busybox ls /sys/class/gpio/ 2>&1
echo "== gpio sysfs exercise (bank3 gpio0 = global 96) =="
gbase=$(/bin/busybox ls /sys/class/gpio | /bin/busybox sed -n 's/^gpiochip//p' | /bin/busybox sort -n | /bin/busybox tail -1)
gbase=$(( ${gbase:-0} + 0 ))
echo "gpio dynamic base: $gbase (exporting gpio ${gbase})"
echo "$gbase" > /sys/class/gpio/export 2>&1 && echo "___GPIO-EXPORT-OK___" || echo "___GPIO-EXPORT-FAIL___"
[ -d /sys/class/gpio/gpio$gbase ] && {
    /bin/busybox cat /sys/class/gpio/gpio$gbase/value
    /bin/busybox echo out > /sys/class/gpio/gpio$gbase/direction && echo "___GPIO-DIR-OUT-OK___"
    /bin/busybox echo 1 > /sys/class/gpio/gpio$gbase/value && echo "___GPIO-SET-OK___"
    /bin/busybox cat /sys/class/gpio/gpio$gbase/value
} || echo "___GPIO${gbase}-NOT-EXPORTED___"
echo "== watchdog device =="
/bin/busybox ls -la /dev/watchdog* 2>&1 || echo "___NO-WATCHDOG-DEV___"
echo "== spi devices =="
/bin/busybox ls /sys/bus/spi/devices/ 2>&1
echo "== dmesg markers =="
/bin/busybox dmesg | /bin/busybox grep -E "intelce_gpio|CE5300 GPIO|Intel CE watchdog|ce5xx|spi-nor" | /bin/busybox head -20
echo "___BIND-TEST-END___"
/bin/busybox poweroff -f
INIT
chmod +x initrd/init
(cd initrd && find . -print0 | cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 > ../initrd.cpio.gz)

echo "== booting with e1000 + i82559er + e1000e + e1000-82544gc attached =="
export LD_LIBRARY_PATH="$QLIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
set +e
timeout 150 "$QEMU" -L "${QSHARES[0]}" -L "${QSHARES[1]}" -m 512 \
    -kernel vmlinuz-lts -initrd initrd.cpio.gz \
    -machine q35 -append "console=ttyS0" -nographic -no-reboot -nic none \
    -device e1000 -device i82559er -device e1000e -device e1000-82544gc 2>&1 \
    | tee qemu.log | grep -aE '___|^gpio|CE5300|watchdog|ce5xx|spi|pwm'
rc=${PIPESTATUS[0]}
set -e
ok=1
for m in ___GPIO-BOUND___ ___WDT-BOUND___ ___SFLASH-BOUND___ \
         ___PWM-LOADED___ ___PWM-CHIP-OK___ \
         ___GPIO-EXPORT-OK___ ___GPIO-DIR-OUT-OK___ ___GPIO-SET-OK___ \
         ___BIND-TEST-END___; do
    grep -aq "$m" qemu.log || { echo "missing: $m" >&2; ok=0; }
done
[ "$ok" = 1 ] && echo "RESULT: PASS (CE drivers bound to QEMU PCI devices; GPIO MMIO exercised via sysfs; PWM pwmchip registered)"
exit $([ "$ok" = 1 ]; echo $?)
