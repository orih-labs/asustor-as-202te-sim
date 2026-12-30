#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Creates sim/sysroot_update (isolated copy used for real `fwupdate fwupdate`
# flow tests) from sim/sysroot.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/sim/sysroot"
DST="$ROOT/sim/sysroot_update"
[ -d "$SRC" ] || { echo "run scripts/prepare_sysroot.sh first"; exit 1; }
rm -rf "$DST"
cp -a "$SRC" "$DST"
# install busybox applet symlinks (tar, xz, cpio, date, ... needed by fwupdate)
"$ROOT/sim/tools/sandbox.sh" "$DST" /bin/busybox --install -s >/dev/null 2>&1 || true
python3 - "$DST" <<'PY'
import sys
p = sys.argv[1] + "/etc/default/nas.conf"
s = open(p).read()
s = (s.replace("Model = XXXXX", "Model = AS-202TE")
      .replace("Lastversion = XXXXX", "Lastversion = 3.5.9.RWM1")
      .replace("Initial = 0", "Initial = 1"))
open(p, "w").write(s)
PY
mkdir -p "$DST/volume1/.@tmp" "$DST/volmain/.@tmp" "$DST/volmain/usr/builtin" "$DST/var/lock" "$DST/var/log" "$DST/mnt/boot"
echo "OK: $DST"
