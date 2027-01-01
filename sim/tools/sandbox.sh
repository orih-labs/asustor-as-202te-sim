#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# sandbox.sh <sysroot_dir> [qemu-i386 args...]
# Runs the static x86_64 qemu-i386 inside an unprivileged proot sandbox rooted
# at <sysroot_dir>.  A private tmpfs directory under /dev/shm is bind-mounted
# as the guest /dev/shm (so statfs reports tmpfs, which glibc shm_open requires)
# and is removed on exit, so nothing leaks to the host /dev/shm.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
SIM="$(dirname "$HERE")"
ROOT="$(cd "$1" && pwd)"
shift
SHM="$(mktemp -d /dev/shm/fwsim.XXXXXX)"
cleanup() {
  chmod -R u+rwX "$SHM" 2>/dev/null || true
  if [ -n "${SIM_CAPTURE_SHM:-}" ]; then
    mkdir -p "$SIM_CAPTURE_SHM"
    cp -a "$SHM"/. "$SIM_CAPTURE_SHM"/ 2>/dev/null || true
  fi
  rm -rf "$SHM"
}
trap cleanup EXIT
SEED="${SIM_SHM_SEED:-$SIM/seed/shm}"
cp -a "$SEED"/. "$SHM"/
chmod 444 "$SHM"/.nas.* 2>/dev/null || true; chmod 666 "$SHM"/HALINFO 2>/dev/null || true
export LD_LIBRARY_PATH="$SIM/tools/proot/root/usr/lib/x86_64-linux-gnu"
EXTRA=()
for bind in ${SIM_EXTRA_BINDS:-}; do
  case "$bind" in *:*) EXTRA+=(-b "$bind");; esac
done
"$SIM/tools/proot/root/usr/bin/proot" \
  -0 -r "$ROOT" -w / \
  -b "$SHM:/dev/shm" \
  "${EXTRA[@]}" \
  /usr/bin/qemu-i386 "$@"
