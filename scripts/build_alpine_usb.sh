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
QEMU_USER="${QEMU_USER:-$ROOT/sim/tools/qemu/root/usr/bin/qemu-i386}"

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
MODS="kernel/drivers/scsi/sd_mod.ko \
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
      kernel/arch/x86/kernel/msr.ko kernel/drivers/hwmon/coretemp.ko \
      kernel/drivers/hwmon/lm63.ko kernel/drivers/rtc/rtc-ds1307.ko \
      kernel/drivers/i2c/i2c-dev.ko kernel/drivers/base/regmap/regmap-i2c.ko"
MODPATHS=""
for m in $MODS; do MODPATHS="$MODPATHS modules/$KERNEL_VER/$m"; done
# shellcheck disable=SC2086
"$UNSQ" -f -d "$WORK/modloop" "$ALPINE_DIR/modloop-lts" $MODPATHS >/dev/null
for m in $MODS; do
    dst="$WORK/initramfs/usr/lib/modules/$KERNEL_VER/$m"
    mkdir -p "$(dirname "$dst")"
    cp "$WORK/modloop/modules/$KERNEL_VER/$m" "$dst"
done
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
cp "$ALPINE_DIR/vmlinuz-lts" "$WORK/rootfs/boot/bzImage"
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
