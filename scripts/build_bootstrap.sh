#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build the i386 kexec USB bootstrap kernel + external initramfs from
# liwei/asustor-kbl (Linux 3.4.26) with a modern host gcc/binutils.
#
# Usage:
#   KBL_SRC=/path/to/asustor-kbl scripts/build_bootstrap.sh [out_dir]
# If KBL_SRC is unset it defaults to third_party/asustor-kbl in this repo and
# clones https://github.com/liwei/asustor-kbl if missing.
#
# Outputs (gitignored under out/bootstrap by default):
#   bzImage              - kernel with CONFIG_KEXEC=y, USB/UHCI/EHCI/Etron,
#                          ext4/vfat, no embedded initramfs
#   initramfs.cpio.gz    - external initramfs with BusyBox, kexec and
#                          bootstrap/init (USB-by-UUID/label scan)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${KBL_SRC:-$ROOT/third_party/asustor-kbl}"
OUT="${1:-$ROOT/out/bootstrap}"
PATCHES=(
    "$ROOT/bootstrap/patches/asustor-kbl-modern-gcc.patch"
    "$ROOT/bootstrap/patches/kbl-ce5300-ehci.patch"
)
JOBS="${JOBS:-$(nproc)}"

if [ ! -d "$SRC" ]; then
    mkdir -p "$(dirname "$SRC")"
    git clone https://github.com/liwei/asustor-kbl "$SRC"
fi

for PATCH in "${PATCHES[@]}"; do
    echo "== applying $(basename "$PATCH") (if not already applied) =="
    if git -C "$SRC" apply --check "$PATCH" 2>/dev/null; then
        git -C "$SRC" apply "$PATCH"
    elif git -C "$SRC" apply --reverse --check "$PATCH" 2>/dev/null; then
        echo "patch already applied"
    else
        echo "ERROR: $PATCH does not apply cleanly to $SRC" >&2
        exit 1
    fi
done
# Old kernel only knows compiler-gcc3.h/gcc4.h; alias the host gcc major
# version (13, 14, ...) to the gcc4 compatibility header.
GCC_MAJOR="$(gcc -dumpversion | cut -d. -f1)"
if [ ! -e "$SRC/include/linux/compiler-gcc${GCC_MAJOR}.h" ]; then
    cp "$SRC/include/linux/compiler-gcc4.h" \
        "$SRC/include/linux/compiler-gcc${GCC_MAJOR}.h"
fi
# arch/x86/boot overrides KBUILD_CFLAGS and does not inherit KCFLAGS;
# pin -std=gnu11 there too (gcc 15 defaults to C23).
if ! grep -q -- '-std=gnu11' "$SRC/arch/x86/boot/Makefile"; then
    sed -i '/KBUILD_CFLAGS[[:space:]]*+=[[:space:]]*$(call cc-option, -m32)/a KBUILD_CFLAGS	+= -std=gnu11' \
        "$SRC/arch/x86/boot/Makefile"
fi
if ! grep -q -- '-std=gnu11' "$SRC/arch/x86/boot/compressed/Makefile"; then
    sed -i '/^KBUILD_CFLAGS[[:space:]]*:=/a KBUILD_CFLAGS += -std=gnu11' \
        "$SRC/arch/x86/boot/compressed/Makefile"
fi

echo "== configuring kernel =="
(
    cd "$SRC"
    make ARCH=x86 kbl_defconfig >/dev/null
    # Recovery-probe extensions (SPI-NOR/MTD, AHCI, MD/RAID, ext4 attrs);
    # see bootstrap/kbl_recovery.config (based on the official ASUSTOR
    # linux-3.4.26-i386.config from asgpl).
    cat "$ROOT/bootstrap/kbl_recovery.config" >> .config
    scripts/config --disable DEBUG_BUGVERBOSE
    scripts/config --enable USB_UHCI_HCD
    scripts/config --set-str INITRAMFS_SOURCE ""
    scripts/config --set-val PHYSICAL_ALIGN 0x400000
    # accept defaults for any newly exposed options
    (yes "" 2>/dev/null || true) | make ARCH=x86 oldconfig >/dev/null
)

echo "== building bzImage with gcc $(gcc -dumpversion) =="
# gcc 14 notes:
# -mno-movbe: avoid MOVBE (Atom CE5315/CE5300 is pre-MOVBE and old gcc 4.6
#   did not emit it for -march=atom; QEMU default qemu32 also lacks it).
# -std=gnu11: gcc 15 defaults to C23 where bool/false are keywords
#   (2012-era kernel headers declare them).
# -fcommon / relaxed diagnostics: 2012-era code on gcc 14+.
make -C "$SRC" ARCH=x86 -j"$JOBS" bzImage \
    KCFLAGS="-std=gnu11 -mno-movbe -fno-pic -fno-pie -fcommon -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=int-conversion" \
    >/dev/null

echo "== building external initramfs =="
mkdir -p "$OUT"
GEN="$SRC/usr/gen_init_cpio"
if [ ! -x "$GEN" ]; then
    make -C "$SRC" ARCH=x86 usr/gen_init_cpio >/dev/null
fi
sed -e "s#KBL_BUSYBOX#$SRC/kbl/busybox-i686#g" \
    -e "s#KBL_KEXEC#$SRC/kbl/kexec-i686#g" \
    -e "s#BOOTSTRAP_INIT#$ROOT/bootstrap/init#g" \
    "$ROOT/bootstrap/initramfs.list" > "$OUT/initramfs.list"
"$GEN" "$OUT/initramfs.list" | gzip -9 > "$OUT/initramfs.cpio.gz"
cp -f "$SRC/arch/x86/boot/bzImage" "$OUT/bzImage"

echo "OK:"
ls -l "$OUT/bzImage" "$OUT/initramfs.cpio.gz"
sha256sum "$OUT/bzImage" "$OUT/initramfs.cpio.gz"
