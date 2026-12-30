#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Package the bootstrap bzImage + external initramfs + original builtin.tgz
# into an ADM .img with fwimg.py (newer version 3.6.0.RAAA).
#
# Output: ${BOOTSTRAP_OUT:-out/bootstrap}/bootstrap.img
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${BOOTSTRAP_OUT:-$ROOT/out/bootstrap}"
EX="${EXTRACTED_DIR:-$ROOT/extracted}"
IMG="$OUT/bootstrap.img"
[ -e "$OUT/bzImage" ] && [ -e "$OUT/initramfs.cpio.gz" ] || {
    echo "missing $OUT/bzImage or initramfs.cpio.gz; run scripts/build_bootstrap.sh" >&2
    exit 1
}
[ -e "$EX/builtin.tgz" ] || { echo "missing $EX/builtin.tgz" >&2; exit 1; }
PARTS="$OUT/imgparts"
rm -rf "$PARTS"; mkdir -p "$PARTS"
cp "$OUT/bzImage" "$PARTS/bzImage"
cp "$OUT/initramfs.cpio.gz" "$PARTS/initramfs"
cp "$EX/builtin.tgz" "$PARTS/builtin.tgz"
for side in builtin.tgz.md5sum builtin.tgz.cksum; do
    [ -e "$EX/$side" ] && cp "$EX/$side" "$PARTS/$side"
done
python3 "$ROOT/sim/tools/fwimg.py" build "$IMG" "$PARTS" \
    'version=3.6.0.RAAA,base_version=3.5.9.RWM1'
rm -rf "$PARTS"
python3 "$ROOT/sim/tools/fwimg.py" verify "$IMG" | grep -E "header_md5|tar_payload|model_as_2xx|architecture_x86"
ls -lh "$IMG"
sha256sum "$IMG"
