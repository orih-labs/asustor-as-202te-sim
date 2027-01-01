#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# build_ce_drivers.sh - build the CE5315 I2C modules (drivers-ce/i2c/) against
# the Alpine linux-lts kernel headers, out of tree, and validate them in QEMU.
#
#   scripts/build_ce_drivers.sh            # build only
#   scripts/build_ce_drivers.sh --test     # build + QEMU load/unload test
#
# Environment notes:
#   - Needs the Alpine `linux-lts-dev` apk (fetched + extracted below) for the
#     7.3.11-0-lts i386 kernel headers, and qemu-system-x86_64 from
#     sim/tools (scripts/install_qemu_system.sh) for --test.
#   - The kernel headers apk does not ship all host tools; this script
#     regenerates what the module build needs:
#       * scripts/mod/modpost (ELF64 host binary; the apk ships an i386 one)
#         including a regenerated scripts/mod/devicetable-offsets.h compiled
#         with -m32 (struct sizes must match the i386 kernel),
#       * scripts/basic/fixdep (rebuilt if not a runnable host binary),
#       * gcc plugins and BTF are disabled in the private header copy.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${CE_BUILD_WORK:-/tmp/opencode/ce-build}"
LTS_VER="7.3.11"
ALPINE_PKG="https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86"
KERNELORG="https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain"
SRC="$ROOT/drivers-ce/i2c"
OUT="$ROOT/out/ce-drivers"
DO_TEST=0
[ "${1:-}" = "--test" ] && DO_TEST=1

command -v gcc >/dev/null || { echo "gcc not found" >&2; exit 1; }
gcc -m32 -x c /dev/null -S -o /dev/null 2>/dev/null || {
    echo "gcc cannot target i386 (-m32); install gcc-multilib" >&2; exit 1
}

mkdir -p "$WORK" "$OUT"
KDIR="$WORK/kdev/usr/src/linux-headers-${LTS_VER}-0-lts"

if [ ! -d "$KDIR" ]; then
    echo "== fetching Alpine linux-lts-dev headers =="
    curl -fsSL -o "$WORK/linux-lts-dev.apk" \
        "$ALPINE_PKG/linux-lts-dev-${LTS_VER}-r0.apk"
    mkdir -p "$WORK/kdev"
    (cd "$WORK/kdev" && tar xzf "$WORK/linux-lts-dev.apk" 2>/dev/null)
fi

# Private copy: disable gcc plugins (their .so is i386-only) and BTF.
sed -i 's/^CONFIG_GCC_PLUGINS=y/# CONFIG_GCC_PLUGINS is not set/; s/^CONFIG_GCC_PLUGIN_LATENT_ENTROPY=y/# CONFIG_GCC_PLUGIN_LATENT_ENTROPY is not set/; s/^CONFIG_DEBUG_INFO_BTF=y/# CONFIG_DEBUG_INFO_BTF is not set/' "$KDIR/.config" "$KDIR/include/config/auto.conf"
sed -i 's/^#define CONFIG_GCC_PLUGINS 1/\/* #undef CONFIG_GCC_PLUGINS *\//; s/^#define CONFIG_GCC_PLUGIN_LATENT_ENTROPY 1/\/* #undef CONFIG_GCC_PLUGIN_LATENT_ENTROPY *\//' "$KDIR/include/generated/autoconf.h"

# Host tools: modpost must be a runnable ELF64 binary with i386 struct sizes.
need_tool_rebuild=0
if [ -x "$KDIR/scripts/mod/modpost" ] && \
   readelf -h "$KDIR/scripts/mod/modpost" 2>/dev/null | grep -q 'ELF64'; then
    : # already good
else
    need_tool_rebuild=1
fi
if [ ! -x "$KDIR/scripts/basic/fixdep" ] || \
   ! readelf -h "$KDIR/scripts/basic/fixdep" 2>/dev/null | grep -q 'ELF64'; then
    need_tool_rebuild=1
fi
if [ "$need_tool_rebuild" = 1 ]; then
    echo "== rebuilding host tools (modpost/fixdev) as ELF64 =="
    [ -e "$KDIR/scripts/mod/devicetable-offsets.c" ] || \
        curl -fsSL -o "$KDIR/scripts/mod/devicetable-offsets.c" \
            "$KERNELORG/scripts/mod/devicetable-offsets.c?h=v${LTS_VER}"
    KINCS="-I$KDIR/include -I$KDIR/include/generated -I$KDIR/include/generated/uapi -I$KDIR/include/uapi -I$KDIR/arch/x86/include -I$KDIR/arch/x86/include/generated -I$KDIR/arch/x86/include/uapi -I$KDIR/arch/x86/include/generated/uapi"
    # devicetable-offsets.h must be compiled with -m32 (i386 struct sizes)
    # and -std=gnu11 (kernel headers use `typedef _Bool bool`, which newer
    # default standards, e.g. gnu23, reject).
    gcc -S -P -m32 -std=gnu11 -nostdinc -D__KERNEL__ \
        -include "$KDIR/include/linux/kconfig.h" $KINCS \
        -o "$KDIR/scripts/mod/devicetable-offsets.s" \
        "$KDIR/scripts/mod/devicetable-offsets.c"
    sed -ne 's:^[[:space:]]*\.ascii[[:space:]]*"\(.*\)".*:\1:; /^->/{s:->#\(.*\):/* \1 */:; s:^->\([^ ]*\) [\$$#]*\([^ ]*\) \(.*\):#define \1 \2 /* \3 */:; s:->::; p;}' \
        "$KDIR/scripts/mod/devicetable-offsets.s" \
        > "$KDIR/scripts/mod/devicetable-offsets.h"
    gcc -O2 -std=gnu11 -I"$KDIR/scripts/mod" -I"$KDIR/scripts/include" \
        "$KDIR/scripts/mod/modpost.c" "$KDIR/scripts/mod/file2alias.c" \
        "$KDIR/scripts/mod/sumversion.c" "$KDIR/scripts/mod/symsearch.c" \
        -o "$KDIR/scripts/mod/modpost"
    gcc -O2 -I"$KDIR/scripts/basic" -I"$KDIR/scripts/include" \
        -I"$KDIR/include" -o "$KDIR/scripts/basic/fixdep" \
        "$KDIR/scripts/basic/fixdep.c" 2>/dev/null || true
fi

echo "== building modules =="
BUILD="$WORK/build"
rm -rf "$BUILD"; mkdir -p "$BUILD"
# One flat build dir with a combined Kbuild so all five CE modules are
# produced in a single modules pass (per-module Kbuilds would overwrite
# each other and leave only the last one built).
cp "$ROOT"/drivers-ce/gpio/intelce-gpio.c \
   "$ROOT"/drivers-ce/watchdog/intelce-wdt.c \
   "$ROOT"/drivers-ce/spi/ce5xx-sflash.c \
   "$SRC"/i2c-pxa.c "$SRC"/i2c-pxa-pci.c \
   "$BUILD"/
cat > "$BUILD/Kbuild" <<'KBLD'
obj-m += i2c-pxa.o i2c-pxa-pci.o intelce_gpio.o intelce_wdt.o ce5xx_sflash.o
intelce_gpio-y  := intelce-gpio.o
intelce_wdt-y   := intelce-wdt.o
ce5xx_sflash-y  := ce5xx-sflash.o
KBLD
make -C "$KDIR" M="$BUILD" modules
rm -f "$OUT"/*.ko
cp "$BUILD"/*.ko "$OUT"/

# Optional QEMU-test build: same sources with CE_QEMU_TEST, which adds
# QEMU-device PCI IDs (pcnet/e1000/rtl8139) to the ID tables so the
# probe/bind path can be exercised offline. NOT for production use.
BUILD_TEST="$WORK/build-test"
rm -rf "$BUILD_TEST"; mkdir -p "$BUILD_TEST"
OUT_TEST="$ROOT/out/ce-drivers-test"
mkdir -p "$OUT_TEST"
for pair in \
    "gpio:intelce_gpio" \
    "watchdog:intelce_wdt" \
    "spi:ce5xx_sflash"; do
    d="${pair%%:*}"; m="${pair##*:}"
    rm -rf "$BUILD_TEST"; mkdir -p "$BUILD_TEST"
    cp "$ROOT/drivers-ce/$d/"*.c "$ROOT/drivers-ce/$d/Kbuild" "$BUILD_TEST"/ 2>/dev/null
    make -C "$KDIR" M="$BUILD_TEST" modules \
        KCFLAGS="-DCE_QEMU_TEST" >/dev/null 2>&1 \
        && cp "$BUILD_TEST/$m.ko" "$OUT_TEST"/ \
        || echo "WARN: qemu-test build failed for $m"
done

echo "== artifacts =="
ls -la "$OUT"
for m in "$OUT"/*.ko; do
    vermagic=$(strings -a "$m" | grep -m1 '^7\.' || true)
    echo "  $(basename "$m"): ${vermagic}"
done
modinfo -F vermagic "$OUT/i2c-pxa.ko" 2>/dev/null || true

if [ "$DO_TEST" = 1 ]; then
    echo "== QEMU load/unload test =="
    exec "$ROOT/scripts/test_ce_drivers_qemu.sh"
fi

echo "RESULT: PASS (modules built for ${LTS_VER}-0-lts)"
