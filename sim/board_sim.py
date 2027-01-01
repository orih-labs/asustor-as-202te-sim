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
import gzip
import hashlib
import os
import random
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
SYNTH_BASELINE = os.path.join(ROOT, "local-runs", "board-sim",
                              "synthetic-baseline.bin")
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
SYNTH_MARKER = "=== SYNTHETIC BASELINE FACTORY OK ==="
KERNEL_OFF = 0x170AAE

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


def find_kbl():
    """Locate the asustor-kbl checkout (populated by build_bootstrap.sh)."""
    for p in (os.environ.get("KBL_SRC"),
              os.path.join(ROOT, "third_party", "asustor-kbl"),
              "/tmp/opencode/asustor-kbl"):
        if p and os.path.isfile(os.path.join(p, "kbl", "busybox-i686")):
            return p
    die("missing asustor-kbl (kbl/busybox-i686); run scripts/build_bootstrap.sh")


def build_marker_ramdisk(dest):
    """Build a tiny initramfs (BusyBox + marker init) for the synthetic baseline."""
    kbl = find_kbl()
    gen = os.path.join(kbl, "usr", "gen_init_cpio")
    if not os.path.isfile(gen):
        die(f"missing {gen}; run scripts/build_bootstrap.sh")
    work = dest + ".d"
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    init = os.path.join(work, "init")
    with open(init, "w") as f:
        f.write("#!/bin/busybox sh\n"
                "/bin/busybox mkdir -p /proc /sys /dev\n"
                "/bin/busybox mount -t proc proc /proc 2>/dev/null\n"
                f"/bin/busybox echo \"{SYNTH_MARKER}\"\n"
                "/bin/busybox poweroff -f\n")
    os.chmod(init, 0o755)
    # Incompressible deterministic padding makes the baseline ramdisk larger
    # than the bootstrap initramfs, so an update writes a smaller payload and
    # the rollback has to restore the original (longer) region.
    pad = os.path.join(work, "padding.bin")
    with open(pad, "wb") as f:
        f.write(random.Random(0x2027).randbytes(2 * 1024 * 1024))
    listp = os.path.join(work, "ramdisk.list")
    bb = os.path.join(kbl, "kbl", "busybox-i686")
    with open(listp, "w") as f:
        f.write(
            "dir /bin 0755 0 0\n"
            "dir /dev 0755 0 0\n"
            "dir /proc 0755 0 0\n"
            "nod /dev/console 0600 0 0 c 5 1\n"
            "nod /dev/ttyS0 0600 0 0 c 4 64\n"
            f"file /bin/busybox {bb} 0755 0 0\n"
            f"file /init {init} 0755 0 0\n"
            f"file /padding.bin {pad} 0644 0 0\n")
    cpio = subprocess.run([gen, listp], check=True, capture_output=True).stdout
    with open(dest, "wb") as f:
        f.write(gzip.compress(cpio, 9))
    shutil.rmtree(work, ignore_errors=True)


def generate_synthetic_baseline(dest):
    """Create a factory-like 16 MiB flash state from generated artifacts only.

    No vendor flash dump is used: the boot region 0x0..0x80000 is an erased
    placeholder (the simulator executes the autoscript instead of CEFDK),
    the baseline kernel is the generated stage-1 bzImage and the baseline
    ramdisk is a generated marker-only initramfs.
    """
    bz = rd(os.path.join(BOOT, "bzImage"))
    rdp = dest + ".ramdisk"
    build_marker_ramdisk(rdp)
    ramdisk = rd(rdp)
    os.unlink(rdp)
    koff = KERNEL_OFF
    roff = koff + len(bz)
    if roff + len(ramdisk) >= 0xFFF000:
        die("synthetic baseline payloads do not fit in flash")
    data = bytearray(b"\xff" * FLASH_SIZE)
    data[koff:koff + len(bz)] = bz
    data[roff:roff + len(ramdisk)] = ramdisk
    entries = [
        (0x0E, 0, mfhtool.ACTIVE_FLAG, 0x000B15F0, 0x00080000, "bl_params"),
        (0x15, 0, mfhtool.ACTIVE_FLAG, SCRIPT_OFF, 0x00000800, "script"),
        (0x07, 0, mfhtool.ACTIVE_FLAG, koff, len(bz), "kernel"),
        (0x0B, 0, mfhtool.ACTIVE_FLAG, roff, len(ramdisk), "ramdisk"),
        (mfhtool.EMPTY_TYPE, 0, mfhtool.ACTIVE_FLAG, FLASH_SIZE, 0, ""),
    ]
    mfh = mfhtool.build_raw(entries)
    data[MFH_OFF:MFH_OFF + len(mfh)] = mfh
    verify_mfh_all(bytes(data), "synthetic baseline")
    script = (f"spi_flash rd 0x{koff:08x} 0x00200000 0x{len(bz):08x}\x00"
              f"spi_flash rd 0x{roff:08x} 0x02000000 0x{len(ramdisk):08x}\x00"
              "bootflash\x00").encode()
    data[SCRIPT_OFF:SCRIPT_OFF + 0x800] = script.ljust(0x800, b"\x00")
    kck = fwimg.posix_cksum(bz)[0]
    ick = fwimg.posix_cksum(ramdisk)[0]
    sp = struct.pack("<7I", 0x200000, len(bz), 0x2000000, len(ramdisk),
                     kck, ick, 0)
    data[BP:BP + len(sp)] = sp
    wr(dest, bytes(data))
    print(f"== board_sim: generated synthetic baseline {dest} ==")
    print(f"  baseline kernel 0x{koff:x} ({len(bz)} bytes), "
          f"ramdisk 0x{roff:x} ({len(ramdisk)} bytes); no flash dump used")


def ensure_qemu():
    if not os.path.exists(QEMU):
        print("missing qemu-system; run scripts/install_qemu_system.sh", file=sys.stderr)
        sys.exit(1)


def verify_mfh_all(data, label="MFH"):
    """Verify all four 0x200-byte MFH copies (present + SHA-256 over 0x1e0)."""
    res = mfhtool.verify_all(data, MFH_OFF)
    for key, info in res.items():
        if not info.get("present") or not info.get("signature_ok"):
            die(f"{label}: {key} absent or SHA-256 mismatch")
    return res


def read_mfh_entries(data, base_off=0):
    blk = data[base_off + MFH_OFF:base_off + MFH_OFF + 0x200]
    ents = mfhtool.parse_entries(blk, 0)
    if not ents.get("present"):
        die("MFH copy0 not present in flash state")
    if not ents.get("signature_ok"):
        die("MFH copy0 SHA-256 mismatch in flash state")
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
    before = rd(state)
    if len(before) != FLASH_SIZE:
        die(f"flash state {state} is not 16 MiB")
    protected_md5 = md5_region(before, 0, 0x80000)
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
    if md5_region(state_data, 0, 0x80000) != protected_md5:
        die("update touched the protected boot region 0x0..0x80000!")
    verify_mfh_all(state_data, "MFH after update")
    ents = read_mfh_entries(state_data)
    bz = rd(os.path.join(BOOT, "bzImage"))
    initr = rd(os.path.join(BOOT, "initramfs.cpio.gz"))
    koff, ksize = ents.get(0x07, (0, 0))
    roff, rsize = ents.get(0x0B, (0, 0))
    if ksize != len(bz) or state_data[koff:koff + ksize] != bz:
        die(f"MFH kernel entry/payload wrong after update: {ents.get(0x07)}")
    if rsize != len(initr) or state_data[roff:roff + rsize] != initr:
        die(f"MFH ramdisk entry/payload wrong after update: {ents.get(0x0B)}")
    bp = read_bootprop(state)
    kc = fwimg.posix_cksum(bz)[0]
    ic = fwimg.posix_cksum(initr)[0]
    if bp != (0x200000, len(bz), 0x2000000, len(initr), kc, ic,
              bp[6]):
        die(f"bootprop not updated as expected: "
            f"{tuple(hex(x) for x in bp)}")
    print(f"  protected boot region 0x0..0x80000 unchanged ({protected_md5})")
    print("  MFH 4 copies: SHA-256 signatures OK")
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
            if expect_kind == "synthfactory":
                marks = (SYNTH_MARKER,)
            else:
                marks = ("Starting stormand", "Starting lcmd", "Starting nasmand")
            while time.time() < deadline:
                if proc.poll() is not None:
                    # the ADM init may shut the machine down cleanly when it
                    # finds no storage (no disks attached) - that still proves
                    # the restored baseline system booted to userspace
                    ok = _log_any(log, *marks)
                    break
                if _log_any(log, *marks):
                    ok = True
                    break
                time.sleep(1)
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


def phase_boot(state, expect_kind, usb, port, synthetic=False):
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
    elif synthetic:
        qemu_boot(work, "console=ttyS0,115200", "synthfactory", None, 0, 240)
        print("  synthetic baseline kernel + initramfs booted in QEMU "
              "(rollback validated)")
    else:
        qemu_boot(work, FACTORY_CMDLINE, "factory", None, 0, 240)
        print("  factory kernel + initramfs booted in QEMU (rollback validated)")
    print(f"  boot ({expect_kind}): PASS")


def phase_rollback(state, backup, synthetic=False):
    print("== board_sim: rollback (restore baseline regions from the backup) ==")
    if not os.path.exists(backup):
        die(f"missing backup {backup}")
    state_data = bytearray(rd(state))
    backup = rd(backup)
    if len(backup) != FLASH_SIZE:
        die("backup is not a 16 MiB flash image")
    baseline_md5 = md5_region(backup, 0, len(backup))
    if not synthetic and baseline_md5 != FACTORY_MD5:
        die("backup md5 != verified factory dump")
    protected_md5 = md5_region(backup, 0, 0x80000)
    ents_b = read_mfh_entries(backup)
    ents_s = read_mfh_entries(bytes(state_data))
    # Regions the update touched, restored from the backup. Payload regions
    # come from both the baseline and the updated MFH: fwupdate can relocate
    # kernel/ramdisk (e.g. on the synthetic baseline), so the restored area
    # must cover the union of both layouts.
    regions = {}
    regions[(MFH_OFF, 0x800)] = "MFH (4 copies + bootprop + SHA)"
    regions[(SCRIPT_OFF, 0x800)] = "boot autoscript"
    regions[(BP, 0x110)] = "sysparam/bootprop block"
    for label, ents in (("baseline", ents_b), ("updated", ents_s)):
        for ty, name in ((0x07, "kernel"), (0x0B, "ramdisk")):
            if ty in ents:
                o, sz = ents[ty]
                regions.setdefault((o, sz), f"{name} region ({label})")
    for (off, size), what in regions.items():
        state_data[off:off + size] = backup[off:off + size]
        print(f"  restored {what} (0x{off:x} +0x{size:x})")
    wr(state, bytes(state_data))
    state_data = rd(state)
    if md5_region(state_data, 0, 0x80000) != protected_md5:
        die("rollback touched the protected boot region 0x0..0x80000!")
    verify_mfh_all(state_data, "MFH after rollback")
    if md5_region(state_data, 0, FLASH_SIZE) != baseline_md5:
        die("flash state != baseline after rollback")
    kind = "synthetic baseline" if synthetic else "factory"
    print(f"  full flash md5 == {kind} ({baseline_md5}); "
          "protected boot region untouched")
    print("  rollback: PASS")


def resolve_baseline(args, generate=False):
    if args.baseline:
        if generate and not os.path.exists(args.baseline):
            die(f"missing baseline {args.baseline}")
        return args.baseline
    if args.synthetic:
        if generate:
            generate_synthetic_baseline(SYNTH_BASELINE)
        return SYNTH_BASELINE
    return FACTORY


def cmd_all(args):
    state = args.flash
    baseline = resolve_baseline(args, generate=True)
    if not os.path.exists(state):
        if not os.path.exists(baseline):
            die(f"no baseline flash at {baseline} to seed the flash state")
        shutil.copy2(baseline, state)
        src = "generated synthetic baseline" if args.synthetic else baseline
        print(f"== board_sim: flash state seeded from {src} ==")
    backup = args.backup or baseline
    phase_update(state, args.img)
    phase_boot(state, "alpine", args.usb, args.port)
    phase_rollback(state, backup, synthetic=args.synthetic)
    phase_boot(state, "factory", None, 0, synthetic=args.synthetic)
    if args.synthetic:
        print("RESULT: PASS (synthetic generated baseline: update -> "
              "boot(alpine) -> rollback -> boot(baseline))")
    else:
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
        p.add_argument("--synthetic", action="store_true",
                       help="generate/use a synthetic baseline flash from "
                            "generated artifacts instead of the factory dump")
        p.add_argument("--baseline", default=None,
                       help="baseline flash image (default: factory dump, or "
                            "generated with --synthetic)")
        if name == "update" or name == "all":
            p.add_argument("--img", default=IMG)
        if name == "boot" or name == "all":
            p.add_argument("--expect", choices=("alpine", "factory"), default="alpine")
            p.add_argument("--usb", default=USB)
            p.add_argument("--port", type=int, default=2224)
        if name == "rollback" or name == "all":
            p.add_argument("--backup", default=None)
    args = ap.parse_args()
    state_dir = os.path.dirname(args.flash)
    os.makedirs(state_dir, exist_ok=True)
    if args.cmd == "update":
        phase_update(args.flash, args.img)
    elif args.cmd == "boot":
        phase_boot(args.flash, args.expect, args.usb, args.port,
                   synthetic=args.synthetic)
    elif args.cmd == "rollback":
        baseline = resolve_baseline(args, generate=True)
        phase_rollback(args.flash, args.backup or baseline,
                       synthetic=args.synthetic)
    else:
        cmd_all(args)


if __name__ == "__main__":
    main()
