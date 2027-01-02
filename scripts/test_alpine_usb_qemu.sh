#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Automated QEMU validation of out/alpine-usb/alpine-usb.img:
# stage-1 bootstrap -> kexec -> Alpine -> OpenRC -> DHCP -> SSH login.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOOT="${BOOTSTRAP_OUT:-$ROOT/out/bootstrap}"
IMG="${ALPINE_USB_IMG:-$ROOT/out/alpine-usb/alpine-usb.img}"
KEY="${ALPINE_SSH_KEY:-$ROOT/out/alpine-usb/id_ed25519_test}"
QSYS="${QSYS_DIR:-$ROOT/sim/tools/qsys}"
PORT="${SSH_PORT:-2222}"
WORK="${ALPINE_USB_TEST_WORK:-/tmp/opencode/as202te-alpine-usb-test}"
QEMU="$QSYS/root/usr/bin/qemu-system-i386"
export LD_LIBRARY_PATH="$QSYS/root/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
for p in "$BOOT/bzImage" "$BOOT/initramfs.cpio.gz" "$IMG" "$KEY" "$QEMU"; do
    [ -e "$p" ] || { echo "missing: $p" >&2; exit 1; }
done
command -v ssh >/dev/null || { echo "ssh client not found" >&2; exit 1; }
mkdir -p "$WORK"
rm -f "$WORK/qemu.log" "$WORK/ssh.log"

QEMU_NIC="user,model=e1000,hostfwd=tcp:127.0.0.1:${PORT}-:22" \
    "$ROOT/scripts/run_alpine_usb_qemu.sh" < /dev/null > "$WORK/qemu.log" 2>&1 &
QPID=$!
cleanup() { kill "$QPID" 2>/dev/null || true; wait "$QPID" 2>/dev/null || true; }
trap cleanup EXIT

ok=0
SSH_CMD='echo ALPINE_USB_SSH_OK; id; uname -a; cat /etc/alpine-release; ip -4 addr show eth0 | head -4'
if [ -e "$ROOT/out/alpine-usb/ce-mode" ]; then
    SSH_CMD="$SSH_CMD; lsmod | grep -q i2c_pxa && echo I2CPXA_MODULES_OK || echo I2CPXA_MODULES_MISSING"
    SSH_CMD="$SSH_CMD; lsmod | grep -q pwm_ce5300 && echo PWM_MODULE_OK || echo PWM_MODULE_MISSING"
    SSH_CMD="$SSH_CMD; dmesg | grep -q 'ehci_hcd: loading out-of-tree module' && echo EHCI_OUTOFTREE_OK || echo EHCI_OUTOFTREE_MISSING"
fi
for _ in $(seq 1 120); do
    if ssh -i "$KEY" -p "$PORT" \
        -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 -o LogLevel=ERROR \
        "root@127.0.0.1" \
        "$SSH_CMD" \
        > "$WORK/ssh.log" 2>&1; then
        ok=1
        break
    fi
    if ! kill -0 "$QPID" 2>/dev/null; then
        break
    fi
    sleep 1
done
if [ "$ok" -ne 1 ]; then
    echo "RESULT: FAIL (SSH did not become reachable)" >&2
    echo "--- ssh.log ---" >&2; cat "$WORK/ssh.log" 2>/dev/null >&2
    echo "--- qemu.log tail ---" >&2; tail -80 "$WORK/qemu.log" 2>/dev/null >&2
    exit 1
fi

# Expected kernel: the version the image was built with (CE_MODULES=1 builds
# the 7.3.11 repo kernel; default is the pinned 3.25.1 netboot kernel).
if [ -e "$ROOT/out/alpine-usb/kernel-version.txt" ]; then
    KERNEL_EXPECTED="$(cat "$ROOT/out/alpine-usb/kernel-version.txt")"
else
    KERNEL_EXPECTED="7.3.9-0-lts"
fi

check_log() {
    grep -q "$1" "$WORK/qemu.log" || {
        echo "missing expected QEMU log line: $1" >&2
        tail -80 "$WORK/qemu.log" >&2
        exit 1
    }
}
check_log "AS-202TE kexec USB bootstrap init"
check_log "boot files found on /dev/sda1"
check_log "kexec load ok, starting kernel"
check_log "Linux version ${KERNEL_EXPECTED}"
check_log "Alpine Init"
check_log "Mounting root: ok"
check_log "Starting sshd"
if grep -aq I2CPXA_MODULES_MISSING "$WORK/ssh.log" 2>/dev/null; then
    echo "RESULT: FAIL (i2c modules not loaded in guest)" >&2
    exit 1
fi
if grep -aq I2CPXA_MODULES_OK "$WORK/ssh.log" 2>/dev/null; then
    echo "i2c modules loaded in guest: OK"
fi
if grep -aq PWM_MODULE_MISSING "$WORK/ssh.log" 2>/dev/null; then
    echo "RESULT: FAIL (pwm-ce5300 module not loaded in guest)" >&2
    exit 1
fi
if grep -aq PWM_MODULE_OK "$WORK/ssh.log" 2>/dev/null; then
    echo "pwm-ce5300 module loaded in guest: OK"
fi
if grep -aq EHCI_OUTOFTREE_MISSING "$WORK/ssh.log" 2>/dev/null; then
    echo "RESULT: FAIL (patched out-of-tree ehci modules not loaded in guest)" >&2
    exit 1
fi
if grep -aq EHCI_OUTOFTREE_OK "$WORK/ssh.log" 2>/dev/null; then
    echo "patched EHCI modules loaded in guest: OK"
fi
grep -q "ALPINE_USB_SSH_OK" "$WORK/ssh.log" || {
    echo "missing SSH marker" >&2; cat "$WORK/ssh.log" >&2; exit 1
}
grep -q "uid=0(root)" "$WORK/ssh.log" || {
    echo "unexpected id output" >&2; cat "$WORK/ssh.log" >&2; exit 1
}
grep -q "3.25.1" "$WORK/ssh.log" || {
    echo "unexpected Alpine release" >&2; cat "$WORK/ssh.log" >&2; exit 1
}
grep -q "state UP" "$WORK/ssh.log" || {
    echo "eth0 not up" >&2; cat "$WORK/ssh.log" >&2; exit 1
}

echo "RESULT: PASS (bootstrap -> Alpine 3.25.1 -> OpenRC -> DHCP -> SSH)"
echo "--- SSH output ---"
cat "$WORK/ssh.log"
echo "logs: $WORK/qemu.log $WORK/ssh.log"
