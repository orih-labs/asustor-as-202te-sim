#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# run_harness.sh - build and run the bare-metal harness that loads the
# reconstructed CEFDK runtime segments in QEMU and calls the REAL
# spi_flash command handler (0x813EFF..0x813EEF) with argv.
#
# Notes:
#  - QEMU maps 0xC0000..0xFFFFF as ROM (option ROM / BIOS), while the
#    CEFDK memory map has RAM there (helpers @0xC0000, S1 @0xF0000).
#    The harness enables 4KB paging to remap those ranges onto writable
#    RAM at 0x200000/0x240000.
#  - The hardware probe 0xeaf8a (needs the CEFDK device registry, built
#    at boot by S1) is patched with a 14-byte stub returning a synthetic
#    SPI flash ID so the command handler's argument parsing path runs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/sim/cefdk-harness"
WORK="${CEFDK_HARNESS_WORK:-/tmp/opencode/cefdk-harness}"
QSYS="$ROOT/sim/tools/qsys"
QEMU="$QSYS/root/usr/bin/qemu-system-i386"
QLIB="$QSYS/root/usr/lib/x86_64-linux-gnu"
QSHARES=("$QSYS/root/usr/share/qemu" "$QSYS/root/usr/share/seabios")

[ -f "$ROOT/out/cefdk-runtime/helpers-0xc0000.bin" ] || \
    python3 "$ROOT/sim/cefdk_runtime.py" >/dev/null
mkdir -p "$WORK"

# firmware-derived blobs + build artefacts stay in the gitignored workdir
cp "$ROOT/out/cefdk-runtime/helpers-0xc0000.bin" "$WORK/helpers.bin"
cp "$ROOT/out/cefdk-runtime/shell-0x800000.bin" "$WORK/shell.bin"
cp "$ROOT/out/cefdk-runtime/s1-0xf0000.bin" "$WORK/s1.bin"

echo "== building harness =="
cd "$WORK"
gcc -m32 -ffreestanding -fno-pic -fno-stack-protector \
    -fno-asynchronous-unwind-tables -O2 -c "$HERE/harness.c" -o "$WORK/harness.o"
gcc -m32 -c "$HERE/multiboot.S" -o "$WORK/multiboot.o"
ld -m elf_i386 -T "$HERE/link.ld" -o "$WORK/harness.elf" \
    "$WORK/harness.o" "$WORK/multiboot.o" 2>/dev/null

echo "== running in QEMU (qemu-system-i386, multiboot) =="
rm -f "$WORK/debugcon.log" "$WORK/serial.log"
export LD_LIBRARY_PATH="$QLIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
set +e
timeout 30 "$QEMU" -L "${QSHARES[0]}" -L "${QSHARES[1]}" \
    -kernel "$WORK/harness.elf" -m 64 -vga none -display none -no-reboot \
    -debugcon "file:$WORK/debugcon.log" -serial "file:$WORK/serial.log" \
    -device isa-debug-exit,iobase=0x501,iosize=0x01 >/dev/null 2>&1
qrc=$?
set -e
echo "qemu exit: $qrc (isa-debug-exit: harness returned 0)"
echo "--- debugcon ---"
cat "$WORK/debugcon.log" 2>/dev/null || true
echo "--- serial ---"
cat "$WORK/serial.log" 2>/dev/null || true

ok=1
grep -q "segments loaded" "$WORK/debugcon.log" || { echo "FAIL: segments not loaded"; ok=0; }
grep -q "CALLING spi_flash (argc=1 -> usage)" "$WORK/debugcon.log" || { echo "FAIL: handler not called"; ok=0; }
grep -q "CALLING spi_flash info" "$WORK/debugcon.log" || { echo "FAIL: handler not called"; ok=0; }
[ "$(grep -c 'RETURNED rc=00000001' "$WORK/debugcon.log")" = 4 ] || { echo "FAIL: unexpected handler return count (want 4 x rc=1)"; ok=0; }
grep -q "Coming soon! Please be patient" "$WORK/serial.log" || { echo "FAIL: info output missing on serial"; ok=0; }
grep -q "Usage:" "$WORK/serial.log" || { echo "FAIL: usage output missing on serial"; ok=0; }
grep -q "spi_flash <rd|wr> <addr> <buffer> <size>" "$WORK/serial.log" || { echo "FAIL: usage line missing on serial"; ok=0; }
[ "$(grep -c 'RETURNED rc=00000003' "$WORK/debugcon.log")" = 2 ] || { echo "FAIL: rd/wr error paths did not return 3"; ok=0; }
grep -q "Invalid SPI NOR addr in bytes: 'zzz'" "$WORK/serial.log" || { echo "FAIL: rd error output missing"; ok=0; }
grep -q 'parseNum(argv\[2\], &addr, "SPI NOR addr in bytes") failed' "$WORK/serial.log" || { echo "FAIL: rd parseNum msg missing"; ok=0; }
grep -q "Invalid size to write in bytes: 'zzz'" "$WORK/serial.log" || { echo "FAIL: wr error output missing"; ok=0; }
grep -q 'parseNum(argv\[4\], &size, "size to write in bytes") failed' "$WORK/serial.log" || { echo "FAIL: wr parseNum msg missing"; ok=0; }
grep -q "HARNESS-EXIT 00000000" "$WORK/debugcon.log" || { echo "FAIL: harness did not exit cleanly"; ok=0; }
grep -q "RD-MATCH" "$WORK/debugcon.log" || { echo "FAIL: real rd path did not copy from virtual flash"; ok=0; }
grep -q "WR-MATCH" "$WORK/debugcon.log" || { echo "FAIL: real wr path did not write to virtual flash"; ok=0; }
grep -q "FAULT" "$WORK/debugcon.log" && { echo "FAIL: fault occurred"; ok=0; }

if [ "$ok" = 1 ]; then
    echo "RESULT: PASS (real CEFDK spi_flash handler: usage, info, error paths and real rd/wr against the virtual flash)"
else
    echo "RESULT: FAIL"
    exit 1
fi
