#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# build_ce_drivers.sh - build the CE5315 out-of-tree modules (I2C, GPIO,
# watchdog, SPI-NOR, PWM) and the CE5300-patched EHCI host modules against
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
#       * scripts/genksyms/genksyms (rebuilt as ELF64 so modules that export
#         symbols still get modversions CRCs),
#       * gcc plugins and BTF are disabled in the private header copy.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${CE_BUILD_WORK:-/tmp/opencode/ce-build}"
LTS_VER="7.3.11"
ALPINE_PKG="https://dl-cdn.alpinelinux.org/alpine/v3.25/main/x86"
# Upstream stable-tree source files; raw.githubusercontent.com avoids the
# kernel.org cgit rate limit seen on shared CI runners and is the fallback
# direction if that is unavailable.
KERNEL_BASES="
https://raw.githubusercontent.com/gregkh/linux/v${LTS_VER}
https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain
"
SRC="$ROOT/drivers-ce/i2c"
OUT="$ROOT/out/ce-drivers"
OUT_EHCI="$ROOT/out/ce-ehci"
EHCI_PATCH_DIR="$ROOT/drivers-ce/ehci"
DO_TEST=0
[ "${1:-}" = "--test" ] && DO_TEST=1

command -v gcc >/dev/null || { echo "gcc not found" >&2; exit 1; }
gcc -m32 -x c /dev/null -S -o /dev/null 2>/dev/null || {
    echo "gcc cannot target i386 (-m32); install gcc-multilib" >&2; exit 1
}

fetch_kernel_file() {
    local rel="$1" out="$2" base url attempt
    for base in $KERNEL_BASES; do
        case "$base" in
            *raw.githubusercontent*)
                url="$base/$rel" ;;
            *)
                url="$base/$rel?h=v${LTS_VER}" ;;
        esac
        for attempt in 1 2 3; do
            if curl -fsSL --connect-timeout 15 --max-time 60 \
                --retry 2 --retry-delay 2 -o "$out" "$url"; then
                return 0
            fi
            sleep $((attempt * 2))
        done
    done
    echo "failed to fetch linux v${LTS_VER} $rel" >&2
    return 1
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
if [ ! -x "$KDIR/scripts/genksyms/genksyms" ] || \
   ! readelf -h "$KDIR/scripts/genksyms/genksyms" 2>/dev/null | grep -q 'ELF64'; then
    need_tool_rebuild=1
fi
if [ "$need_tool_rebuild" = 1 ]; then
    echo "== rebuilding host tools (modpost/fixdev/genksyms) as ELF64 =="
    [ -e "$KDIR/scripts/mod/devicetable-offsets.c" ] || \
        fetch_kernel_file scripts/mod/devicetable-offsets.c \
            "$KDIR/scripts/mod/devicetable-offsets.c"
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
    # genksyms is needed for modules that export symbols (CONFIG_MODVERSIONS).
    G="$KDIR/scripts/genksyms"
    gcc -O2 -std=gnu11 -I"$G" -I"$KDIR/scripts/include" \
        "$G/genksyms.c" "$G/parse.tab.c" "$G/lex.lex.c" \
        -o "$G/genksyms"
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
   "$ROOT"/drivers-ce/pwm/pwm-ce5300.c \
   "$SRC"/i2c-pxa.c "$SRC"/i2c-pxa-pci.c \
   "$BUILD"/
cat > "$BUILD/Kbuild" <<'KBLD'
obj-m += i2c-pxa.o i2c-pxa-pci.o intelce_gpio.o intelce_wdt.o ce5xx_sflash.o pwm-ce5300.o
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
    "spi:ce5xx_sflash" \
    "pwm:pwm-ce5300"; do
    d="${pair%%:*}"; m="${pair##*:}"
    rm -rf "$BUILD_TEST"; mkdir -p "$BUILD_TEST"
    cp "$ROOT/drivers-ce/$d/"*.c "$ROOT/drivers-ce/$d/Kbuild" "$BUILD_TEST"/ 2>/dev/null
    make -C "$KDIR" M="$BUILD_TEST" modules \
        KCFLAGS="-DCE_QEMU_TEST" >/dev/null 2>&1 \
        && cp "$BUILD_TEST/$m.ko" "$OUT_TEST"/ \
        || echo "WARN: qemu-test build failed for $m"
done

echo "== building CE5300-patched EHCI modules =="
# The CE5300's three EHCI cores (TDI 192e:0101, rev >= 6) need openHC's
# quirk set (skip SBRN/port-wake reads that shadow a BAR; has_hostpc +
# has_usbmode_ex) or ehci_setup() times out and USB is dead on the modern
# kernel. Alpine ships ehci-hcd/ehci-pci as modules, so we build patched
# replacements out of tree against the same kernel headers and the CE-mode
# image overwrites the stock .ko files with these.
EHCI_CACHE="$WORK/ehci-src/drivers/usb/host"
EHCI_FILES="ehci-hcd.c ehci.h ehci-dbg.c ehci-timer.c ehci-hub.c ehci-mem.c \
ehci-q.c ehci-sched.c ehci-sysfs.c ehci-sh.c ehci-ps3.c ehci-ppc-of.c \
ehci-xilinx-of.c ehci-grlib.c pci-quirks.h ehci-pci.c"
if [ ! -f "$EHCI_CACHE/ehci-pci.c" ]; then
    echo "== fetching Linux v${LTS_VER} EHCI sources =="
    mkdir -p "$EHCI_CACHE"
    for f in $EHCI_FILES; do
        [ -s "$EHCI_CACHE/$f" ] && continue
        fetch_kernel_file "drivers/usb/host/$f" "$EHCI_CACHE/$f"
    done
fi
EHCI_BUILD="$WORK/ehci-build"
rm -rf "$EHCI_BUILD"
mkdir -p "$EHCI_BUILD/drivers/usb/host"
cp "$EHCI_CACHE"/* "$EHCI_BUILD/drivers/usb/host/"
for p in "$EHCI_PATCH_DIR"/openHC-*.patch; do
    patch --batch --forward -d "$EHCI_BUILD" -p1 < "$p"
done
cat > "$EHCI_BUILD/drivers/usb/host/Makefile" <<'EMK'
obj-m += ehci-hcd.o ehci-pci.o
EMK
make -C "$KDIR" M="$EHCI_BUILD/drivers/usb/host" modules
mkdir -p "$OUT_EHCI"
rm -f "$OUT_EHCI"/*.ko
cp "$EHCI_BUILD/drivers/usb/host/ehci-hcd.ko" \
   "$EHCI_BUILD/drivers/usb/host/ehci-pci.ko" "$OUT_EHCI"/

echo "== artifacts =="
ls -la "$OUT" "$OUT_EHCI"
for m in "$OUT"/*.ko "$OUT_EHCI"/*.ko; do
    if command -v modinfo >/dev/null 2>&1; then
        vermagic=$(modinfo -F vermagic "$m" 2>/dev/null || true)
    else
        vermagic=$(strings -a "$m" | grep -m1 '^7\.' || true)
    fi
    echo "  $(basename "$m"): ${vermagic}"
done

if [ "$DO_TEST" = 1 ]; then
    echo "== QEMU load/unload test =="
    exec "$ROOT/scripts/test_ce_drivers_qemu.sh"
fi

echo "RESULT: PASS (modules built for ${LTS_VER}-0-lts)"
