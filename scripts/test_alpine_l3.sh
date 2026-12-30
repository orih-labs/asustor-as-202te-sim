#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Full L3 QEMU test: stage-1 bootstrap -> kexec -> Alpine Linux 3.25.1 x86
# kernel/initramfs -> ext4 root partition -> userspace marker on ttyS0.
#
# Downloads Alpine assets on first run into ${ALPINE_DIR:-out/alpine}
# (gitignored). Requires scripts/build_bootstrap.sh, qemu system, parted,
# mke2fs, cpio, gzip, depmod, and (auto-fetched if missing) unsquashfs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOOT="${BOOTSTRAP_OUT:-$ROOT/out/bootstrap}"
QSYS="${QSYS_DIR:-$ROOT/sim/tools/qsys}"
ALPINE_DIR="${ALPINE_DIR:-$ROOT/out/alpine}"
WORK="${L3_WORK:-/tmp/opencode/as202te-alpine-l3}"
ALPINE_VER=3.25.1
KERNEL_VER=7.3.9-0-lts
BASE="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86"

QEMU="$QSYS/root/usr/bin/qemu-system-i386"
export LD_LIBRARY_PATH="$QSYS/root/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

mkdir -p "$ALPINE_DIR" "$WORK"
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

[ -e "$BOOT/bzImage" ] && [ -e "$BOOT/initramfs.cpio.gz" ] || {
    echo "missing bootstrap output; run scripts/build_bootstrap.sh" >&2
    exit 1
}
[ -x "$QEMU" ] || { echo "missing qemu; run scripts/install_qemu_system.sh" >&2; exit 1; }

UNSQ="$(command -v unsquashfs || true)"
if [ -z "$UNSQ" ]; then
    TOOLS="$WORK/sqfs-tools"
    mkdir -p "$TOOLS"
    (cd "$TOOLS" && apt-get download squashfs-tools >/dev/null 2>&1 && \
        dpkg-deb -x squashfs-tools*.deb root)
    UNSQ="$TOOLS/root/usr/bin/unsquashfs"
fi

echo "== preparing Alpine initramfs with sd_mod/ext4 =="
rm -rf "$WORK/initramfs" "$WORK/modloop" "$WORK/root"
mkdir -p "$WORK/initramfs" "$WORK/modloop"
(cd "$WORK/initramfs" && gzip -dc "$ALPINE_DIR/initramfs-lts" | \
    cpio -idm --no-absolute-filenames 2>/dev/null)
MODS="kernel/drivers/scsi/sd_mod.ko kernel/fs/ext4/ext4.ko \
      kernel/fs/jbd2/jbd2.ko kernel/fs/mbcache.ko kernel/lib/crc/crc16.ko"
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

echo "== preparing Alpine rootfs + boot files on partitioned USB image =="
mkdir -p "$WORK/root"
tar -xzf "$ALPINE_DIR/alpine-minirootfs-$ALPINE_VER-x86.tar.gz" -C "$WORK/root"
mkdir -p "$WORK/root/boot"
cp "$ALPINE_DIR/vmlinuz-lts" "$WORK/root/boot/bzImage"
cp "$WORK/initramfs-lts-ext4" "$WORK/root/boot/ramdisk"
echo "console=ttyS0,115200 root=/dev/sda1 rw rootfstype=ext4 modules=sd-mod,usb-storage,ext4" \
    > "$WORK/root/boot/cmdline"
cat > "$WORK/root/l3-marker.sh" <<'MARKER'
#!/bin/busybox sh
/bin/busybox echo "=== ALPINE L3 USERSHELL OK ==="
/bin/busybox echo "ALPINE_RELEASE=$(/bin/busybox cat /etc/alpine-release)"
/bin/busybox uname -a
/bin/busybox cat /proc/cmdline
/bin/busybox sleep 1
/bin/busybox poweroff -f
MARKER
chmod 755 "$WORK/root/l3-marker.sh"
cat > "$WORK/root/etc/inittab" <<'INITTAB'
ttyS0::respawn:/l3-marker.sh
::ctrlaltdel:/sbin/reboot
::shutdown:/bin/umount -a -r
INITTAB

truncate -s 128M "$WORK/usb.img"
parted -s "$WORK/usb.img" mklabel msdos mkpart primary ext4 1MiB 100% set 1 boot on
mke2fs -q -t ext4 -L ALPINEUSB \
    -O ^64bit,^metadata_csum,^metadata_csum_seed,^orphan_file,^flex_bg,^mmp,^casefold \
    -E offset=1048576 -d "$WORK/root" -F "$WORK/usb.img" 127M

echo "== booting QEMU: bootstrap -> kexec -> Alpine 3.25.1 x86 -> userspace =="
set +e
START=$(date +%s)
timeout "${L3_TIMEOUT:-120}" "$QEMU" \
    -L "$QSYS/root/usr/share/qemu" -m 1024 \
    -kernel "$BOOT/bzImage" -initrd "$BOOT/initramfs.cpio.gz" \
    -append "console=ttyS0,115200 bootlabel=ALPINEUSB" \
    -nographic -no-reboot -nic none \
    -drive if=none,id=usbdisk,format=raw,file="$WORK/usb.img" \
    -device usb-ehci,id=ehci -device usb-storage,bus=ehci.0,drive=usbdisk \
    > "$WORK/qemu.log" 2>&1
rc=$?
set -e
ELAPSED=$(( $(date +%s) - START ))
echo "qemu exit: $rc elapsed: ${ELAPSED}s"

check() {
    if ! grep -q "$1" "$WORK/qemu.log"; then
        echo "missing expected log line: $1" >&2
        tail -80 "$WORK/qemu.log" >&2
        exit 1
    fi
}
check "AS-202TE kexec USB bootstrap init"
check "boot files found on /dev/sda1"
check "kexec load ok, starting kernel"
check "Linux version $KERNEL_VER"
check "Alpine Init"
check "Mounting root: ok"
check "=== ALPINE L3 USERSHELL OK ==="
check "ALPINE_RELEASE=$ALPINE_VER"
echo "RESULT: PASS (bootstrap -> Alpine $ALPINE_VER x86 userspace)"
grep -E "AS-202TE kexec|boot files found|kexec load ok|Linux version $KERNEL_VER|Alpine Init|Mounting root: ok|ALPINE L3 USERSHELL OK|ALPINE_RELEASE=" "$WORK/qemu.log" | tail -20
