#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# L3 test: boot the kernel/initramfs payload extracted from the POST-BOOTSTRAP
# flash image (produced by l2bootstrap.py with SIM_FLASH_BASE) and drive the
# same bootstrap -> kexec -> Alpine chain as the normal L3 tests.
#
# Usage:
#   scripts/test_bootstrap_l3_flash.sh            # full chain -> Alpine SSH
#   scripts/test_bootstrap_l3_flash.sh --stage2   # kexec handoff marker only
# Env:
#   POST_FLASH=<path>       post-bootstrap flash image (default
#                           local-runs/post-bootstrap-flash.bin)
#   BOOTSTRAP_OUT / ALPINE_USB_IMG / QSYS_DIR / SSH_PORT as in the other L3
#   tests (defaults unchanged).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
POST="${POST_FLASH:-$ROOT/local-runs/post-bootstrap-flash.bin}"
MODE="alpine"
if [ "${1:-}" = "--stage2" ]; then MODE="stage2"; fi
WORK="${POST_FLASH_WORK:-/tmp/opencode/as202te-postflash}"
[ -e "$POST" ] || { echo "missing post-bootstrap flash: $POST" >&2; exit 1; }
[ -x "$ROOT/sim/tools/qsys/root/usr/bin/qemu-system-i386" ] || {
    echo "missing qemu-system-i386; run scripts/install_qemu_system.sh" >&2; exit 1; }
rm -rf "$WORK"; mkdir -p "$WORK"

python3 - "$POST" "$WORK" "$ROOT" <<'PY'
import os
import sys

post, work, root = sys.argv[1], sys.argv[2], sys.argv[3]
sys.path.insert(0, os.path.join(root, "sim", "tools"))
import mfhtool  # noqa: E402

raw = open(post, "rb").read()
raw_mfh = raw[0x80000:0x80000 + mfhtool.RAW_SIZE]
res = mfhtool.verify_all(raw_mfh, 0)
entries = []
for c in range(4):
    info = res[f"copy{c}@+0x{c * 0x200:03X}"]
    if info.get("present") and info.get("signature_ok"):
        entries.extend(info["entries"])
got = {e["type"]: (e["offset"], e["size"]) for e in entries}
if 0x07 not in got or 0x0B not in got:
    print("FAIL: kernel/ramdisk MFH entries missing in post-flash:", got)
    sys.exit(1)
koff, ksize = got[0x07]
roff, isize = got[0x0B]
with open(os.path.join(work, "bzImage"), "wb") as f:
    f.write(raw[koff:koff + ksize])
with open(os.path.join(work, "initramfs.cpio.gz"), "wb") as f:
    f.write(raw[roff:roff + isize])
print(f"extracted kernel  0x{koff:08x}+0x{ksize:08x} -> {work}/bzImage")
print(f"extracted ramdisk 0x{roff:08x}+0x{isize:08x} -> {work}/initramfs.cpio.gz")
PY

if [ "$MODE" = "stage2" ]; then
    BOOTSTRAP_OUT="$WORK" "$ROOT/scripts/test_bootstrap_l3.sh"
else
    BOOTSTRAP_OUT="$WORK" "$ROOT/scripts/test_alpine_usb_qemu.sh"
fi
