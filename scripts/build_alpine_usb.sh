#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build a bootable Alpine Linux 3.25.1 x86 USB disk image for bootstrap/QEMU.
#
# Output:
#   out/alpine-usb/alpine-usb.img         (MBR + one ext4 partition, label ALPINEUSB)
#   out/alpine-usb/alpine-usb.img.sha256
#   out/alpine-usb/README.txt
#
# The root partition contains a functional OpenRC Alpine rootfs, serial getty
# on ttyS0 (root password: root), and:
#   /boot/bzImage   = Alpine vmlinuz-lts (7.3.9-0-lts)
#   /boot/ramdisk   = Alpine initramfs-lts rebuilt with sd_mod/ext4 modules
#   /boot/cmdline   = console=ttyS0,115200 root=UUID=... rw rootfstype=ext4
#
# Stage-1 bootstrap/init reads this layout and kexecs into Alpine.  Boot it in
# QEMU with scripts/run_alpine_usb_qemu.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${ALPINE_USB_OUT:-$ROOT/out/alpine-usb}"
ALPINE_DIR="${ALPINE_DIR:-$ROOT/out/alpine}"
WORK="${ALPINE_USB_WORK:-/tmp/opencode/as202te-alpine-usb-build}"
IMG_SIZE="${ALPINE_USB_SIZE:-256M}"
PART_OFFSET=1048576          # 1 MiB (2048 sectors)
ALPINE_VER=3.25.1
KERNEL_VER=7.3.9-0-lts
BASE="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86"
REPO="https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86"
QEMU_USER="${QEMU_USER:-$ROOT/sim/tools/qemu/root/usr/bin/qemu-i386}"

# CE_MODULES=1: build for the current Alpine repo kernel (7.3.11-0-lts)
# instead of the pinned 3.25.1 netboot kernel (7.3.9-0-lts) and embed the
# CE5315 hardware modules (out/ce-drivers, built by
# scripts/build_ce_drivers.sh), the CE5300-patched EHCI modules
# (out/ce-ehci, same build script) plus the asustor fan/RTC services.
# This is the image variant for the real AS-202TE (fan + RTC support);
# the default build stays identical to before (QEMU validation only).
CE_MODULES="${CE_MODULES:-0}"
CE_KERNEL_VER="7.3.11-0-lts"
CE_KERNEL_APK="linux-lts-7.3.11-r0.apk"
CE_KERNEL_APK_SHA="0805a5598505920598a3f84bd6da2e31c8b8ceee643d0a41a79b5c2ac9573c8d"

mkdir -p "$OUT" "$ALPINE_DIR" "$WORK"

fetch() {
    local name="$1" url="$2" sha="$3"
    local path="$ALPINE_DIR/$name"
    if [ ! -e "$path" ]; then
        echo "downloading $name ..."
        curl -fsSL -o "$path" "$url"
    fi
    local got
    got="$(sha256sum "$path" | awk '{print $1}')"
    if [ "$got" != "$sha" ]; then
        echo "sha256 mismatch for $path: $got != $sha" >&2
        exit 1
    fi
}

if [ "$CE_MODULES" = 1 ]; then
    [ -d "$ROOT/out/ce-drivers" ] && [ -f "$ROOT/out/ce-ehci/ehci-pci.ko" ] || {
        echo "CE_MODULES=1 needs out/ce-drivers and out/ce-ehci; run scripts/build_ce_drivers.sh" >&2
        exit 1
    }
    fetch "$CE_KERNEL_APK" "$REPO/$CE_KERNEL_APK" "$CE_KERNEL_APK_SHA"
fi
fetch vmlinuz-lts "$BASE/netboot-$ALPINE_VER/vmlinuz-lts" \
    822ae681b4dfb36e586f600013ee490cc0e48b578ff41a18d314d55ef551a024
fetch initramfs-lts "$BASE/netboot-$ALPINE_VER/initramfs-lts" \
    9bfb95eccd94e41451cae42e46e41d47b54eb19e90f373fc0614a402987382f1
fetch modloop-lts "$BASE/netboot-$ALPINE_VER/modloop-lts" \
    41d82858c24f00038431cb59b7876d9bbaeee8bae4c53c0268d0389036702511
fetch "alpine-minirootfs-$ALPINE_VER-x86.tar.gz" \
    "$BASE/alpine-minirootfs-$ALPINE_VER-x86.tar.gz" \
    791a9ba30055c227a16aa05a0a21fc8c5c25c148861b0ce238c6082ca892d17e

[ -x "$QEMU_USER" ] || { echo "missing qemu-i386; run scripts/install_tooling.sh" >&2; exit 1; }
UNSQ="$(command -v unsquashfs || true)"
if [ -z "$UNSQ" ]; then
    TOOLS="$WORK/sqfs-tools"
    if [ ! -x "$TOOLS/root/usr/bin/unsquashfs" ]; then
        mkdir -p "$TOOLS"
        (cd "$TOOLS" && apt-get download squashfs-tools >/dev/null 2>&1 && \
            dpkg-deb -x squashfs-tools*.deb root)
    fi
    UNSQ="$TOOLS/root/usr/bin/unsquashfs"
fi

# fakeroot is needed so files inside the ext4 image are owned by uid/gid 0
# (e.g. /var/empty must be owned by root for sshd privilege separation).
if command -v fakeroot >/dev/null 2>&1; then
    FAKEROOT_WRAP=(fakeroot --)
else
    FR="$WORK/fakeroot"
    if [ ! -x "$FR/root/usr/bin/fakeroot-tcp" ]; then
        mkdir -p "$FR"
        (cd "$FR" && apt-get download fakeroot libfakeroot >/dev/null 2>&1 && \
            dpkg-deb -x fakeroot_*.deb root && dpkg-deb -x libfakeroot_*.deb root)
    fi
    FAKEROOT_WRAP=("$FR/root/usr/bin/fakeroot-tcp" \
        -l "$FR/root/usr/lib/x86_64-linux-gnu/libfakeroot/libfakeroot-tcp.so" \
        -f "$FR/root/usr/bin/faked-tcp" --)
fi

rm -rf "$WORK/initramfs" "$WORK/modloop" "$WORK/rootfs"
mkdir -p "$WORK/initramfs" "$WORK/modloop" "$WORK/rootfs"

echo "== building Alpine initramfs with sd_mod + ext4 =="
(cd "$WORK/initramfs" && gzip -dc "$ALPINE_DIR/initramfs-lts" | \
    cpio -idm --no-absolute-filenames 2>/dev/null)
# Modules required for the AS-202TE boot/data path (USB/SATA/RAID/ext4).
# Base modules needed for the AS-202TE boot/data path (USB/SATA/RAID/ext4),
# plus filesystems and hardware-monitor/thermal/RTC modules identified by
# reverse engineering the ADM 3.5.9 rootfs (see docs/ADM-REVERSE-ENGINEERING.md).
# The base Alpine initramfs already provides e1000, ehci-pci, xhci-pci,
# usb-storage/uas, i2c-core and hwmon.
MODS="kernel/drivers/scsi/scsi_mod.ko kernel/drivers/scsi/scsi_common.ko \
      kernel/drivers/scsi/sd_mod.ko \
      kernel/drivers/net/ethernet/intel/e1000/e1000.ko \
      kernel/net/packet/af_packet.ko \
      kernel/drivers/usb/core/usbcore.ko kernel/drivers/usb/common/usb-common.ko \
      kernel/drivers/usb/host/ehci-hcd.ko kernel/drivers/usb/host/ehci-pci.ko \
      kernel/drivers/usb/host/xhci-hcd.ko kernel/drivers/usb/host/xhci-pci.ko \
      kernel/drivers/usb/storage/usb-storage.ko kernel/drivers/usb/storage/uas.ko \
      kernel/drivers/ata/ahci.ko kernel/drivers/ata/libahci.ko kernel/drivers/ata/libata.ko \
      kernel/drivers/md/raid0.ko kernel/drivers/md/raid1.ko \
      kernel/drivers/md/raid10.ko kernel/drivers/md/raid456.ko \
      kernel/crypto/async_tx/async_tx.ko kernel/crypto/async_tx/async_xor.ko \
      kernel/crypto/async_tx/async_pq.ko kernel/crypto/async_tx/async_memcpy.ko \
      kernel/crypto/async_tx/async_raid6_recov.ko kernel/lib/raid/xor/xor.ko \
      kernel/lib/raid/raid6/raid6_pq.ko \
      kernel/fs/ext4/ext4.ko kernel/fs/jbd2/jbd2.ko \
      kernel/fs/mbcache.ko kernel/lib/crc/crc16.ko \
      kernel/fs/btrfs/btrfs.ko kernel/lib/crypto/libblake2b.ko \
      kernel/arch/x86/kernel/msr.ko \
      kernel/drivers/i2c/i2c-core.ko kernel/drivers/i2c/i2c-smbus.ko \
      kernel/drivers/i2c/i2c-dev.ko kernel/drivers/base/regmap/regmap-i2c.ko \
      kernel/drivers/hwmon/hwmon.ko kernel/drivers/hwmon/coretemp.ko \
      kernel/drivers/hwmon/lm63.ko kernel/drivers/rtc/rtc-ds1307.ko"
if [ "$CE_MODULES" != 1 ]; then
    # Legacy (7.3.9 netboot) layout: scsi/usb core and hwmon/i2c core come
    # from the stock initramfs or are built-in; only add what the old tree
    # actually ships, to stay byte-compatible with the validated baseline.
    MODS=$(printf '%s\n' $MODS | grep -vE 'scsi_mod|scsi_common|usbcore|usb-common|ehci-|xhci-|usb-storage|uas|i2c-core|i2c-smbus|hwmon\.ko' | tr '\n' ' ')
fi
MODPATHS=""
for m in $MODS; do MODPATHS="$MODPATHS modules/$KERNEL_VER/$m"; done
if [ "$CE_MODULES" = 1 ]; then
    # Repo-kernel mode: vmlinuz + module tree come from the linux-lts apk
    # (the pinned netboot modloop matches the older kernel only).
    KERNEL_VER="$CE_KERNEL_VER"
    KERNEL_IMAGE="$ALPINE_DIR/ce-kernel/boot/vmlinuz-lts"
    mkdir -p "$ALPINE_DIR/ce-kernel/boot" "$WORK/apkroot" "$WORK/modloop"
    python3 - "$ALPINE_DIR/$CE_KERNEL_APK" "$WORK/apkroot" <<'PY'
import tarfile, sys
t = tarfile.open(sys.argv[1])
vm = [x for x in t.getmembers() if x.name.endswith('boot/vmlinuz-lts')][0]
t.extract(vm, sys.argv[2])
mods = [x for x in t.getmembers()
        if x.name.startswith('lib/modules/') and x.name.endswith('.ko.gz')]
t.extractall(sys.argv[2], members=mods, filter='tar')
PY
    mkdir -p "$ALPINE_DIR/ce-kernel"
    cp "$WORK/apkroot/boot/vmlinuz-lts" "$KERNEL_IMAGE"
    for m in $MODS; do
        dst="$WORK/modloop/modules/$KERNEL_VER/$m"
        mkdir -p "$(dirname "$dst")"
        gunzip -c "$WORK/apkroot/lib/modules/$KERNEL_VER/${m%.ko}.ko.gz" > "$dst"
    done
else
    KERNEL_IMAGE="$ALPINE_DIR/vmlinuz-lts"
    # shellcheck disable=SC2086
    "$UNSQ" -f -d "$WORK/modloop" "$ALPINE_DIR/modloop-lts" $MODPATHS >/dev/null
fi
for m in $MODS; do
    dst="$WORK/initramfs/usr/lib/modules/$KERNEL_VER/$m"
    mkdir -p "$(dirname "$dst")"
    cp "$WORK/modloop/modules/$KERNEL_VER/$m" "$dst"
done
if [ "$CE_MODULES" = 1 ]; then
    # CE5315 hardware modules into the boot tree so they are present before
    # switch_root as well (fan/RTC safety); place each under its subsystem.
    for ko in "$ROOT"/out/ce-drivers/*.ko; do
        case "$(basename "$ko")" in
            i2c-pxa*.ko)    subdir=drivers/i2c/busses ;;
            intelce_gpio.ko) subdir=drivers/gpio ;;
            intelce_wdt.ko) subdir=drivers/watchdog ;;
            ce5xx_sflash.ko) subdir=drivers/spi ;;
            pwm-ce5300.ko)  subdir=drivers/pwm ;;
            *)              subdir=drivers/misc ;;
        esac
        dst="$WORK/initramfs/usr/lib/modules/$KERNEL_VER/kernel/$subdir/$(basename "$ko")"
        mkdir -p "$(dirname "$dst")"
        cp "$ko" "$dst"
    done
    # Replace the stock Alpine ehci-hcd/ehci-pci with the CE5300-patched
    # builds (skip SBRN/port-wake config reads that shadow a BAR, has_hostpc
    # + has_usbmode_ex). Needed before switch_root because root is on USB.
    for ko in ehci-hcd ehci-pci; do
        dst="$WORK/initramfs/usr/lib/modules/$KERNEL_VER/kernel/drivers/usb/host/$ko.ko"
        mkdir -p "$(dirname "$dst")"
        cp "$ROOT/out/ce-ehci/$ko.ko" "$dst"
    done
fi
depmod -b "$WORK/initramfs" "$KERNEL_VER"
(cd "$WORK/initramfs" && find . -print0 | \
    cpio --null -o -H newc --owner=0:0 2>/dev/null | gzip -9 > "$WORK/initramfs-lts-ext4")

echo "== building Alpine 3.25.1 x86 OpenRC rootfs =="
tar -xzf "$ALPINE_DIR/alpine-minirootfs-$ALPINE_VER-x86.tar.gz" -C "$WORK/rootfs"
cp /etc/resolv.conf "$WORK/rootfs/etc/resolv.conf"
printf 'https://dl-cdn.alpinelinux.org/alpine/v3.25/main\nhttps://dl-cdn.alpinelinux.org/alpine/v3.25/community\n' \
    > "$WORK/rootfs/etc/apk/repositories"
# install OpenRC + OpenSSH; --no-scripts avoids unshare/chroot in the
# unprivileged build (host keys are generated by the sshd init script at boot)
"$QEMU_USER" -L "$WORK/rootfs" "$WORK/rootfs/sbin/apk" \
    --root "$WORK/rootfs" --no-cache --no-scripts add \
    openrc busybox-openrc busybox-mdev-openrc openssh mdadm >/dev/null || true
[ -x "$WORK/rootfs/usr/sbin/sshd" ] || { echo "openssh installation failed" >&2; exit 1; }
[ -x "$WORK/rootfs/sbin/mdadm" ] || { echo "mdadm installation failed" >&2; exit 1; }

# Ensure base directories / mounts exist.
mkdir -p "$WORK/rootfs"/{boot,dev,proc,sys,run,tmp,var/log,etc/local.d,etc/network}
chmod 1777 "$WORK/rootfs/tmp" "$WORK/rootfs/run" 2>/dev/null || true
[ -e "$WORK/rootfs/etc/mtab" ] || [ -L "$WORK/rootfs/etc/mtab" ] || ln -s /proc/mounts "$WORK/rootfs/etc/mtab"
[ -e "$WORK/rootfs/var/run" ] || [ -L "$WORK/rootfs/var/run" ] || ln -s /run "$WORK/rootfs/var/run"

# OpenRC runlevels (minimal server set; networking/sshd can be enabled later).
for s in devfs mdev procfs sysfs dmesg hwdrivers seedrng; do
    ln -sf "/etc/init.d/$s" "$WORK/rootfs/etc/runlevels/sysinit/$s"
done
for s in bootmisc hostname modules sysctl sysfsconf localmount swap networking; do
    ln -sf "/etc/init.d/$s" "$WORK/rootfs/etc/runlevels/boot/$s"
done
ln -sf /etc/init.d/local "$WORK/rootfs/etc/runlevels/default/local"
ln -sf /etc/init.d/sshd "$WORK/rootfs/etc/runlevels/default/sshd"
for s in mount-ro killprocs savecache; do
    ln -sf "/etc/init.d/$s" "$WORK/rootfs/etc/runlevels/shutdown/$s"
done

# Serial console getty + standard OpenRC boot.
cat > "$WORK/rootfs/etc/inittab" <<'INITTAB'
# /etc/inittab
::sysinit:/sbin/openrc sysinit
::sysinit:/sbin/openrc boot
::wait:/sbin/openrc default

tty1::respawn:/sbin/getty 38400 tty1
ttyS0::respawn:/sbin/getty -L 115200 ttyS0 vt100

::ctrlaltdel:/sbin/reboot
::shutdown:/sbin/openrc shutdown
INITTAB

# Root login policy.
#   BENCH_MODE=1 (default): password "root" on serial + PasswordAuthentication
#     yes for the QEMU validation tests.
#   BENCH_MODE=0 (production): root password locked unless ROOT_PW_HASH is
#     provided; sshd requires key auth only (PermitRootLogin
#     prohibit-password, PasswordAuthentication no) and SSH_PUBKEY must point
#     to the operator's real public key (the bench test key is refused).
if [ "${BENCH_MODE:-1}" = "1" ]; then
    if [ -n "${ROOT_PW_HASH:-}" ]; then ROOT_HASH="$ROOT_PW_HASH"
    else ROOT_HASH="$(openssl passwd -6 -salt as202te root)"; fi
    ROOT_SHADOW="$ROOT_HASH"
    SSH_PERMIT='PermitRootLogin yes'
    SSH_PASSWD='PasswordAuthentication yes'
    TESTKEY_MODE=1
else
    if [ -n "${ROOT_PW_HASH:-}" ]; then ROOT_SHADOW="$ROOT_PW_HASH"
    else ROOT_SHADOW='!'; fi   # locked password; key-auth-only login
    [ -n "${SSH_PUBKEY:-}" ] || { echo "BENCH_MODE=0 requires SSH_PUBKEY=<path to operator public key>" >&2; exit 1; }
    SSH_PERMIT='PermitRootLogin prohibit-password'
    SSH_PASSWD='PasswordAuthentication no'
    TESTKEY_MODE=0
fi
python3 - "$WORK/rootfs/etc/shadow" "$ROOT_SHADOW" <<'PY'
import sys
p, h = sys.argv[1], sys.argv[2]
lines = open(p).read().splitlines()
out, done = [], False
for line in lines:
    if line.startswith('root:'):
        parts = line.split(':')
        parts[1] = h
        out.append(':'.join(parts)); done = True
    else:
        out.append(line)
if not done:
    out.insert(0, f'root:{h}:0:0:99999:7:::')
open(p, 'w').write('\n'.join(out) + '\n')
PY
chmod 640 "$WORK/rootfs/etc/shadow"
printf 'console\nttyS0\ntty1\ntty2\ntty3\ntty4\ntty5\ntty6\n' > "$WORK/rootfs/etc/securetty"

# Basic network config (DHCP on eth0; networking enabled in boot runlevel).
cat > "$WORK/rootfs/etc/network/interfaces" <<'IFACES'
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp
IFACES
echo as202te > "$WORK/rootfs/etc/hostname"

if [ "$CE_MODULES" = 1 ]; then
    # AS-202TE hardware services: load the CE i2c modules at boot, instantiate
    # the LM63 fan controller / DS1307 RTC via the standard sysfs new_device
    # interface (no device tree on x86), and run a conservative fan-control
    # loop. On a machine without the LM63 (QEMU/bench) everything is a
    # logged no-op. Fan curve MUST be re-validated on real hardware.
    mkdir -p "$WORK/rootfs/etc/conf.d" "$WORK/rootfs/usr/sbin"
    printf 'i2c-pxa\ni2c-pxa-pci\n' >> "$WORK/rootfs/etc/modules"
    # verbose boot output (helps diagnosing module/service issues on hardware)
    sed -i 's/^#rc_verbose=.*/rc_verbose=yes/' "$WORK/rootfs/etc/rc.conf"
    cat > "$WORK/rootfs/usr/sbin/asustor-fan.sh" <<'FANSH'
#!/bin/sh
# Conservative fan-control loop for the LM63 at i2c-2 0x4c.
# PWM steps: <45C 40%, <55C 60%, <65C 80%, >=65C 100%.
# Fail-safe: fan report of 0 RPM with pwm>0 -> force 100%.
# On machines without the LM63 hwmon device this loops idle (never exits,
# so the OpenRC service stays "started" on bench/QEMU systems).
CONF=${ASUSTOR_FAN_CONF:-/etc/asustor-fan.conf}
POLL=${FAN_POLL:-5}
log() { echo "asustor-fan: $*" >&2; }
find_hwmon() {
    for h in /sys/class/hwmon/hwmon*; do
        [ -e "$h/fan1_input" ] && { echo "$h"; return 0; }
    done
    return 1
}
cpu_temp() {
    for h in /sys/class/hwmon/hwmon*; do
        [ -e "$h/temp1_input" ] && { cat "$h/temp1_input"; return 0; }
    done
    echo ""
}
pwm_for() {
    t=$1
    if   [ "$t" -ge 65000 ]; then echo 255
    elif [ "$t" -ge 55000 ]; then echo 204
    elif [ "$t" -ge 45000 ]; then echo 153
    else echo 102
    fi
}
log "starting (poll ${POLL}s)"
prev=""
while :; do
    HWMON=$(find_hwmon)
    if [ -z "$HWMON" ]; then
        [ -z "${NOTED:-}" ] && { log "no LM63 hwmon (fan1_input) yet - idle"; NOTED=1; }
        sleep "$POLL"; continue
    fi
    [ -z "${STARTED:-}" ] && { log "controlling $HWMON"; STARTED=1; }
    t=$(cpu_temp)
    if [ -n "$t" ]; then
        p=$(pwm_for "$t")
        if [ "$p" != "$prev" ]; then
            echo "$p" > "$HWMON/pwm1" 2>/dev/null && prev=$p
        fi
        rpm=$(cat "$HWMON/fan1_input" 2>/dev/null)
        if [ -n "$p" ] && [ "$p" != "0" ] && [ "$rpm" = "0" ]; then
            log "FAIL-SAFE: pwm=$p but fan reports 0 rpm -> 100%"
            echo 255 > "$HWMON/pwm1" 2>/dev/null
            prev=255
        fi
    fi
    sleep "$POLL"
done
FANSH
    cat > "$WORK/rootfs/usr/sbin/asustor-hwsetup.sh" <<'HWSETUP'
#!/bin/sh
# Instantiate the AS-202TE I2C devices once the buses exist:
#   LM63 fan controller  on i2c-2 0x4c, DS1307 RTC on i2c-3 0x68.
# Uses the standard new_device sysfs interface (x86 has no device tree).
log() { echo "asustor-hwsetup: $*" >&2; }
# Load the CE i2c modules explicitly and verbosely: the generic 'modules'
# service uses modprobe -q (silent failures) and its ordering relative to
# hwdrivers is not deterministic; this makes the hardware bring-up reliable.
for m in i2c-pxa i2c-pxa-pci pwm-ce5300; do
    # /proc/modules normalizes '-' to '_' in module names.
    modname=$(echo "$m" | tr '-' '_')
    if ! grep -q "^$modname " /proc/modules 2>/dev/null; then
        modprobe "$m" 2>&1 | while read -r l; do log "modprobe $m: $l"; done
        grep -q "^$modname " /proc/modules 2>/dev/null \
            && log "$m loaded" || log "ERROR: $m failed to load"
    else
        log "$m already loaded"
    fi
done
instantiate() { # bus chip addr
    dev=/sys/bus/i2c/devices/$1/new_device
    if [ -e "$dev" ]; then
        echo "$2 $3" > "$dev" 2>/dev/null && log "$2 on $1 at $3 ok" \
            || log "$2 on $1 at $3 failed"
    else
        log "$1 not present"
    fi
}
# wait briefly for the i2c-pxa-pci bus enumeration
n=0
while [ $n -lt 10 ]; do
    [ -d /sys/bus/i2c/devices/i2c-0 ] && break
    sleep 1; n=$((n+1))
done
[ -d /sys/bus/i2c/devices/i2c-0 ] || { log "no i2c buses (no CE hardware?)"; exit 0; }
instantiate i2c-2 lm63 0x4c
instantiate i2c-3 ds1307 0x68
exit 0
HWSETUP
    cat > "$WORK/rootfs/etc/init.d/asustor-hwsetup" <<'RCSVC'
#!/sbin/openrc-run
description="Instantiate AS-202TE I2C devices (LM63 fan, DS1307 RTC)"
command="/bin/sh"
command_args="/usr/sbin/asustor-hwsetup.sh"
depend() {
    after hwdrivers modules
}
RCSVC
    cat > "$WORK/rootfs/etc/init.d/asustor-fan" <<'RCSVC'
#!/sbin/openrc-run
description="AS-202TE fan control loop (LM63)"
command="/bin/sh"
command_args="/usr/sbin/asustor-fan.sh"
pidfile="/run/asustor-fan.pid"
command_background="yes"
depend() {
    need localmount
    after asustor-hwsetup
}
RCSVC
    chmod +x "$WORK/rootfs/usr/sbin/asustor-fan.sh" \
             "$WORK/rootfs/usr/sbin/asustor-hwsetup.sh" \
             "$WORK/rootfs/etc/init.d/asustor-fan" \
             "$WORK/rootfs/etc/init.d/asustor-hwsetup"
    ln -sf /etc/init.d/asustor-hwsetup "$WORK/rootfs/etc/runlevels/boot/asustor-hwsetup"
    ln -sf /etc/init.d/asustor-fan "$WORK/rootfs/etc/runlevels/default/asustor-fan"
    # buzzer tool (build with scripts/build_buzzctrl.sh; optional)
    if [ -f "$ROOT/out/buzzctrl/buzzctrl" ]; then
        install -m 0755 "$ROOT/out/buzzctrl/buzzctrl" "$WORK/rootfs/usr/sbin/buzzctrl"
    else
        echo "note: out/buzzctrl/buzzctrl missing - run scripts/build_buzzctrl.sh to include buzzctrl" >&2
    fi
fi

# SSH server: bench root/root + generated test key in out/alpine-usb/.
# Host keys are generated by the OpenRC sshd service on first boot.
mkdir -p "$WORK/rootfs/root/.ssh" "$WORK/rootfs/var/empty"
chmod 700 "$WORK/rootfs/root/.ssh"
chmod 711 "$WORK/rootfs/var/empty"
if [ "${TESTKEY_MODE:-1}" = "1" ]; then
    if [ ! -e "$OUT/id_ed25519_test" ]; then
        ssh-keygen -q -t ed25519 -N '' -f "$OUT/id_ed25519_test" >/dev/null
    fi
    SSH_PUBKEY_FILE="$OUT/id_ed25519_test.pub"
else
    SSH_PUBKEY_FILE="${SSH_PUBKEY:?}"
fi
cp "$SSH_PUBKEY_FILE" "$WORK/rootfs/root/.ssh/authorized_keys"
chmod 600 "$WORK/rootfs/root/.ssh/authorized_keys"
cat >> "$WORK/rootfs/etc/ssh/sshd_config" <<SSHD
$SSH_PERMIT
$SSH_PASSWD
PubkeyAuthentication yes
SSHD

# Install boot files and rootfs.
# Install the initramfs module tree into the rootfs so modprobe/network/USB
# modules are available after switch_root.
mkdir -p "$WORK/rootfs/lib"
cp -a "$WORK/initramfs/usr/lib/modules" "$WORK/rootfs/lib/modules"
mkdir -p "$WORK/rootfs/boot"
cp "$KERNEL_IMAGE" "$WORK/rootfs/boot/bzImage"
cp "$WORK/initramfs-lts-ext4" "$WORK/rootfs/boot/ramdisk"
ROOT_UUID="$(cat /proc/sys/kernel/random/uuid)"
echo "console=ttyS0,115200 root=UUID=$ROOT_UUID rw rootfstype=ext4 modules=sd-mod,usb-storage,ext4" \
    > "$WORK/rootfs/boot/cmdline"
cat > "$WORK/rootfs/etc/fstab" <<FSTAB
UUID=$ROOT_UUID / ext4 rw,noatime 0 0
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devpts /dev/pts devpts defaults 0 0
tmpfs /tmp tmpfs defaults 0 0
FSTAB
# record UUID for the runner/README
echo "$ROOT_UUID" > "$OUT/root-uuid.txt"
if [ "$CE_MODULES" = 1 ]; then
    echo "$KERNEL_VER" > "$OUT/kernel-version.txt"
    echo "1" > "$OUT/ce-mode"
else
    echo "$KERNEL_VER" > "$OUT/kernel-version.txt"
    rm -f "$OUT/ce-mode"
fi

echo "== creating partitioned USB image =="
IMG="$OUT/alpine-usb.img"
rm -f "$IMG"
truncate -s "$IMG_SIZE" "$IMG"
parted -s "$IMG" mklabel msdos mkpart primary ext4 1MiB 100% set 1 boot on
# ext4 size in MiB = total size - 1 MiB
TOTAL_MB=$(( $(stat -c %s "$IMG") / 1048576 ))
PART_MB=$(( TOTAL_MB - 1 ))
"${FAKEROOT_WRAP[@]}" bash -c '
    chown -R 0:0 "$1"
    mke2fs -q -t ext4 -L ALPINEUSB -U "$2" \
        -O ^64bit,^metadata_csum,^metadata_csum_seed,^orphan_file,^flex_bg,^mmp,^casefold \
        -E offset=1048576 -d "$1" -F "$3" "${4}M"
' _ "$WORK/rootfs" "$ROOT_UUID" "$IMG" "$PART_MB"

sha256sum "$IMG" > "$IMG.sha256"
cat > "$OUT/README.txt" <<INFO
Alpine Linux ${ALPINE_VER} x86 USB validation image
===================================================
Image:       $IMG
Size:        $IMG_SIZE (MBR + one ext4 partition, label ALPINEUSB)
Root UUID:   $ROOT_UUID
Root login:  root / root  (serial ttyS0 getty; change for real use)
SSH key:     $OUT/id_ed25519_test (bench key, authorized for root)

Production build (no bench credentials):
  BENCH_MODE=0 SSH_PUBKEY=/path/to/id_ed25519.pub \
      scripts/build_alpine_usb.sh
  -> root password locked (or ROOT_PW_HASH), PasswordAuthentication no,
     PermitRootLogin prohibit-password, authorized key from SSH_PUBKEY.
SSH login:   ssh -i $OUT/id_ed25519_test -p 2222 root@127.0.0.1

Boot inside QEMU using the stage-1 USB bootstrap:
  scripts/run_alpine_usb_qemu.sh

Boot with QEMU user networking + SSH port forward:
  QEMU_NIC='user,model=e1000,hostfwd=tcp:127.0.0.1:2222-:22' scripts/run_alpine_usb_qemu.sh

Manual QEMU command:
  QS=sim/tools/qsys
  LD_LIBRARY_PATH=\$QS/root/usr/lib/x86_64-linux-gnu \\
    \$QS/root/usr/bin/qemu-system-i386 -L \$QS/root/usr/share/qemu \\
    -m 1024 -nographic -no-reboot -nic none \\
    -kernel out/bootstrap/bzImage -initrd out/bootstrap/initramfs.cpio.gz \\
    -append "console=ttyS0,115200 bootlabel=ALPINEUSB" \\
    -drive if=none,id=usbdisk,format=raw,file=out/alpine-usb/alpine-usb.img \\
    -device usb-ehci,id=ehci -device usb-storage,bus=ehci.0,drive=usbdisk

Serial console: ttyS0 115200 8N1; QEMU serial is stdio.
Exit QEMU: Ctrl+A then X (or issue poweroff -f inside guest).
INFO
ls -lh "$IMG" "$IMG.sha256"
echo "OK: $IMG"
