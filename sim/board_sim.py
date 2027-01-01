#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""board_sim - validate the full AS-202TE flash procedure in QEMU, offline.

Maintains one 16 MiB flash STATE file (a stand-in for the real chip) and
runs the three procedures of the revival plan against it:

  update    real `fwupdate` (ADM binary, L2 sandbox + fake MTD) applies
            out/bootstrap/bootstrap.img to the state; verifies the CEFDK
            region is untouched and the MFH/bootprop were rewritten.
  boot      executes the **autoscript recorded in the flash state** (the
            same `spi_flash rd`/`bootflash` script the real CEFDK runs),
            extracts kernel+initramfs per the bootprop (with the RedBoot
            POSIX-cksum check replicated), and boots them in QEMU:
              --expect alpine  -> bootstrap kexecs the USB image; SSH in
              --expect factory -> factory kernel+initramfs boot (rollback
                                  validation)
  rollback  restores the factory regions from the verified backup
            (MFH + bootprop, kernel, ramdisk) into the state, verifies
            md5s (CEFDK region untouched; full image == factory), ready
            for `boot --expect factory`.

`all` runs update -> boot(alpine) -> rollback -> boot(factory).

This validates the *content and control flow* of the whole procedure
offline. The CEFDK/RedBoot loader itself is not emulated (see
docs/CEFDK-RE.md); its role here is performed by the recorded autoscript
plus the bootprop check - which is exactly the data path the real loader
consumes.
"""
import argparse
import hashlib
import os
import shutil
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))      # sim/
ROOT = os.path.dirname(HERE)                           # repo root
QSYS = os.path.join(HERE, "tools", "qsys")
QEMU = os.path.join(QSYS, "root", "usr", "bin", "qemu-system-i386")
QLIB = os.path.join(QSYS, "root", "usr", "lib", "x86_64-linux-gnu")
QSHARES = [os.path.join(QSYS, "root", "usr", "share", "qemu"),
           os.path.join(QSYS, "root", "usr", "share", "seabios")]
SYSROOT_UPDATE = os.path.join(HERE, "sysroot_update")
BOOT = os.path.join(ROOT, "out", "bootstrap")
IMG = os.path.join(BOOT, "bootstrap.img")
FACTORY = os.path.join(ROOT, "local-runs", "mtd0.bin")
USB = os.path.join(ROOT, "out", "alpine-usb", "alpine-usb.img")
USB_KEY = os.path.join(ROOT, "out", "alpine-usb", "id_ed25519_test")

FLASH_SIZE = 0x1000000
MFH_OFF = 0x80000
BP = 0xB65F0                      # sysparam/bootprop block (bl_params+0x5000)
SCRIPT_OFF = 0x80800
CEFDK_MD5 = "ca14e2b7211282672a9ff6cad0c11155"
FACTORY_MD5 = "cd6b44232b43cbe78a68b49bb57b53ca"
FACTORY_CMDLINE = ("console=ttyS0,115200 ramdisk_size=16384 init=/init "
                   "memmap=exactmap memmap=128K@128K memmap=711M@1M vmalloc=586M "
                   "bootdev=flash errno=0 blstate=0 disknum=0 debugmsg=none")

sys.path.insert(0, os.path.join(HERE, "tools"))
import fwimg  # noqa: E402
import mfhtool  # noqa: E402


def rd(path):
    with open(path, "rb") as f:
        return f.read()


def wr(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def md5_region(data, off, size):
    return hashlib.md5(data[off:off + size]).hexdigest()


def die(msg):
    print(f"RESULT: FAIL - {msg}")
    sys.exit(1)


def ensure_qemu():
    if not os.path.exists(QEMU):
        print("missing qemu-system; run scripts/install_qemu_system.sh", file=sys.stderr)
        sys.exit(1)


def read_mfh_entries(data, base_off=0):
    ents = mfhtool.parse_entries(data[base_off + MFH_OFF:base_off + MFH_OFF + 0x200], 0)
    if not ents.get("present"):
        die("MFH copy0 not present in flash state")
    return {e["type"]: (e["offset"], e["size"]) for e in ents["entries"]}


def read_bootprop(state):
    """7 words at 0xb65f0: kload, ksize, rload, rsize, cksum_k, cksum_i, cksum_b."""
    data = rd(state)
    return struct.unpack_from("<7I", data, BP)


def phase_update(state, img):
    print("== board_sim: update (real fwupdate over the flash state) ==")
    if not os.path.exists(img):
        die(f"missing {img}; run scripts/build_bootstrap_img.sh")
    if not os.path.isdir(SYSROOT_UPDATE):
        die(f"missing {SYSROOT_UPDATE}; run scripts/prepare_update_sysroot.sh")
    env = dict(os.environ, SIM_FLASH_BASE=state)
    r = subprocess.run([sys.executable, os.path.join(HERE, "tools", "l2bootstrap.py")],
                       cwd=HERE, env=env, capture_output=True, text=True, timeout=900)
    print(r.stdout[-3000:])
    if r.returncode != 0:
        print(r.stderr[-2000:])
        die("fwupdate update phase failed (see above)")
    # persist the flash state written by fwupdate (sysroot fake MTD)
    mtd = os.path.join(SYSROOT_UPDATE, "dev", "mtd0")
    shutil.copy2(mtd, state)
    state_data = rd(state)
    if md5_region(state_data, 0, 0x80000) != CEFDK_MD5:
        die("update touched the CEFDK region!")
    ents = read_mfh_entries(rd(state))
    bz = rd(os.path.join(BOOT, "bzImage"))
    initr = rd(os.path.join(BOOT, "initramfs.cpio.gz"))
    if ents.get(0x07) != (0x170AAE, len(bz)):
        die(f"MFH kernel entry wrong after update: {ents.get(0x07)}")
    bp = read_bootprop(state)
    kc = fwimg.posix_cksum(bz)[0]
    ic = fwimg.posix_cksum(initr)[0]
    if bp != (0x200000, len(bz), 0x2000000, len(initr), kc, ic,
              bp[6]):
        die(f"bootprop not updated as expected: "
            f"{tuple(hex(x) for x in bp)}")
    print(f"  CEFDK region md5 unchanged ({CEFDK_MD5})")
    print(f"  MFH kernel/ramdisk + bootprop updated for the bootstrap "
          f"({len(bz)}/{len(initr)} bytes, cksums ok)")
    print("  update: PASS")


def exec_autoscript(state, work):
    """Execute the autoscript recorded in the flash state (CEFDK's boot script)."""
    state_data = rd(state)
    raw = state_data[SCRIPT_OFF:SCRIPT_OFF + 0x800]
    known = ("spi_flash", "bootflash", "bootkernel", "script")
    cmds = []
    for c in raw.split(b"\x00"):
        text = c.decode("latin1", "replace")
        if text.strip() and text.split()[0] in known:
            cmds.append(text.strip())
    print(f"  autoscript: {' | '.join(cmds)}")
    kernel = ramdisk = None
    for c in cmds:
        parts = c.split()
        if parts[:2] == ["spi_flash", "rd"]:
            off, vma, size = (int(x, 0) for x in parts[2:5])
            blob = state_data[off:off + size]
            if vma == 0x200000:
                kernel = blob
            elif vma == 0x2000000:
                ramdisk = blob
            else:
                die(f"autoscript rd to unexpected vma 0x{vma:x}")
        elif parts[:1] == ["bootflash"]:
            break
        else:
            die(f"unsupported autoscript command: {c}")
    if kernel is None or ramdisk is None:
        die("autoscript did not load kernel+ramdisk")
    # RedBoot's boot-time bootprop check: POSIX cksums of both payloads
    bp = read_bootprop(state)
    kload, ksize, rload, rsize, kck, ick, _bck = bp
    if len(kernel) != ksize:
        die(f"kernel size {len(kernel)} != bootprop {ksize}")
    if len(ramdisk) != rsize:
        die(f"ramdisk size {len(ramdisk)} != bootprop {rsize}")
    if fwimg.posix_cksum(kernel) != (kck, ksize):
        die("kernel POSIX cksum mismatch vs bootprop (RedBoot would refuse)")
    if fwimg.posix_cksum(ramdisk) != (ick, rsize):
        die("ramdisk POSIX cksum mismatch vs bootprop (RedBoot would refuse)")
    wr(os.path.join(work, "kernel.bin"), kernel)
    wr(os.path.join(work, "ramdisk.bin"), ramdisk)
    print(f"  bootprop cksums verified (kernel 0x{kck:08x}, initramfs 0x{ick:08x})")


def qemu_boot(work, cmdline, expect_kind, usb, port, timeout):
    ensure_qemu()
    log = os.path.join(work, f"boot-{expect_kind}.log")
    cmd = [QEMU, "-L", QSHARES[0], "-L", QSHARES[1], "-m", "1024",
           "-kernel", os.path.join(work, "kernel.bin"),
           "-initrd", os.path.join(work, "ramdisk.bin"),
           "-append", cmdline, "-nographic", "-no-reboot"]
    if expect_kind == "alpine":
        cmd += ["-nic", f"user,model=e1000,hostfwd=tcp:127.0.0.1:{port}-:22"]
        if usb:
            cmd += ["-drive", f"if=none,id=usbdisk,format=raw,file={usb}",
                    "-device", "usb-ehci,id=ehci",
                    "-device", "usb-storage,bus=ehci.0,drive=usbdisk"]
    else:
        cmd += ["-nic", "none"]
    env = dict(os.environ, LD_LIBRARY_PATH=QLIB)
    with open(log, "wb") as logf:
        proc = subprocess.Popen(cmd, stdout=logf, stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL, env=env)
        deadline = time.time() + timeout
        ok = False
        if expect_kind == "alpine":
            import sshpoll  # local helper below (defined at module bottom)
            ok = sshpoll.wait_ssh(port, USB_KEY, deadline, log)
        else:
            while time.time() < deadline:
                if proc.poll() is not None:
                    # the ADM init may shut the machine down cleanly when it
                    # finds no storage (no disks attached) - that still proves
                    # the restored factory system booted to userspace
                    ok = _log_any(log, "Starting stormand", "Starting lcmd",
                                  "Starting nasmand")
                    break
                if _log_any(log, "Starting stormand", "Starting lcmd",
                            "Starting nasmand"):
                    ok = True
                    break
                time.sleep(2)
        proc.terminate()
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()
    if not ok:
        with open(log, errors="replace") as f:
            tail = f.read()[-2500:]
        print(tail)
        die(f"boot (--expect {expect_kind}) did not reach the expected markers")
    return log


def _log_any(path, *needles):
    """True if ANY needle appears in the log (service start order varies)."""
    try:
        with open(path, "rb") as f:
            data = f.read()
        return any(n.encode() in data for n in needles)
    except FileNotFoundError:
        return False


def _log_has(path, *needles):
    try:
        with open(path, errors="replace") as f:
            return all(n in f.read() for n in needles)
    except FileNotFoundError:
        return False


def phase_boot(state, expect_kind, usb, port):
    print(f"== board_sim: boot from flash state (expect: {expect_kind}) ==")
    work = os.path.join(os.path.dirname(state), f"boot-{expect_kind}")
    os.makedirs(work, exist_ok=True)
    exec_autoscript(state, work)
    if expect_kind == "alpine":
        cmdline = "console=ttyS0,115200 bootlabel=ALPINEUSB"
        if not usb or not os.path.exists(usb):
            die(f"alpine boot needs the USB image ({usb})")
        qemu_boot(work, cmdline, "alpine", usb, port, 420)
        print("  bootstrap -> kexec -> Alpine: SSH OK")
    else:
        qemu_boot(work, FACTORY_CMDLINE, "factory", None, 0, 240)
        print("  factory kernel + initramfs booted in QEMU (rollback validated)")
    print(f"  boot ({expect_kind}): PASS")


def phase_rollback(state, backup):
    print("== board_sim: rollback (restore factory regions from the backup) ==")
    if not os.path.exists(backup):
        die(f"missing backup {backup}")
    state_data = bytearray(rd(state))
    backup = rd(backup)
    if len(backup) != FLASH_SIZE:
        die("backup is not a 16 MiB flash image")
    if md5_region(backup, 0, len(backup)) != FACTORY_MD5:
        die("backup md5 != verified factory dump")
    ents = read_mfh_entries(backup)
    koff, ksize = ents[0x07]
    roff, rsize = ents[0x0B]
    # regions the update touched, restored from the backup:
    for off, size, what in [(MFH_OFF, 0x800, "MFH (4 copies + bootprop + SHA)"),
                            (SCRIPT_OFF, 0x800, "boot autoscript"),
                            (koff, ksize, "kernel region"),
                            (roff, rsize, "ramdisk region"),
                            (BP, 0x110, "sysparam/bootprop block")]:
        state_data[off:off + size] = backup[off:off + size]
        print(f"  restored {what} (0x{off:x} +0x{size:x})")
    wr(state, bytes(state_data))
    state_data = rd(state)
    if md5_region(state_data, 0, 0x80000) != CEFDK_MD5:
        die("rollback touched the CEFDK region!")
    if md5_region(state_data, 0, FLASH_SIZE) != FACTORY_MD5:
        die("flash state != factory dump after rollback")
    print(f"  full flash md5 == factory ({FACTORY_MD5}); CEFDK region untouched")
    print("  rollback: PASS")


def cmd_all(args):
    state = args.flash
    if not os.path.exists(state):
        if not os.path.exists(FACTORY):
            die(f"no factory dump at {FACTORY} to seed the flash state")
        shutil.copy2(FACTORY, state)
        print(f"== board_sim: flash state seeded from {FACTORY} ==")
    phase_update(state, args.img)
    phase_boot(state, "alpine", args.usb, args.port)
    phase_rollback(state, args.backup)
    phase_boot(state, "factory", None, 0)
    print("RESULT: PASS (full procedure: update -> boot(alpine) -> "
          "rollback -> boot(factory))")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("update", "boot", "rollback", "all"):
        p = sub.add_parser(name)
        p.add_argument("--flash", default=os.path.join(ROOT, "local-runs",
                                                       "board-sim", "flash-state.bin"))
        if name == "update" or name == "all":
            p.add_argument("--img", default=IMG)
        if name == "boot" or name == "all":
            p.add_argument("--expect", choices=("alpine", "factory"), default="alpine")
            p.add_argument("--usb", default=USB)
            p.add_argument("--port", type=int, default=2224)
        if name == "rollback" or name == "all":
            p.add_argument("--backup", default=FACTORY)
    args = ap.parse_args()
    state_dir = os.path.dirname(args.flash)
    os.makedirs(state_dir, exist_ok=True)
    if args.cmd == "update":
        phase_update(args.flash, args.img)
    elif args.cmd == "boot":
        phase_boot(args.flash, args.expect, args.usb, args.port)
    elif args.cmd == "rollback":
        phase_rollback(args.flash, args.backup)
    else:
        cmd_all(args)


if __name__ == "__main__":
    main()
