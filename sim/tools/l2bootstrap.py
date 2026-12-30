#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""L2 test: install the custom bootstrap .img into fake flash with real fwupdate.

Requires:
  - out/bootstrap/bzImage, out/bootstrap/initramfs.cpio.gz from build_bootstrap.sh
  - out/bootstrap/bootstrap.img from build_bootstrap_img.sh
  - sim/sysroot_update prepared (scripts/prepare_update_sysroot.sh)

Runs the real fwupdate fwupdate flow with the MTD mock against the custom
bootstrap image and verifies MFH entries, generated RedBoot autoscript,
bootprop/sysparam POSIX checksums, and the kernel/initramfs payloads.
"""
import hashlib
import os
import shutil
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.dirname(HERE)
ROOT = os.path.dirname(SIM)
SYSROOT = os.path.join(SIM, "sysroot_update")
BOOT = os.path.join(ROOT, "out", "bootstrap")
IMG = os.path.join(BOOT, "bootstrap.img")
EXTRACTED = os.path.join(ROOT, "extracted")
sys.path.insert(0, HERE)
import fwimg  # noqa: E402
import mfhtool  # noqa: E402
import l2update  # noqa: E402

FLASH_SIZE = 16 * 1024 * 1024
MFH_OFF = 0x80000
BP = 0x0B15F0
SCRIPT_OFF = 0x170A04
KERNEL_OFF = 0x170AAE


def main():
    for p in (IMG, os.path.join(BOOT, "bzImage"), os.path.join(BOOT, "initramfs.cpio.gz"),
              os.path.join(EXTRACTED, "builtin.tgz")):
        if not os.path.exists(p):
            print("FAIL: missing", p)
            return 1
    l2update.prepare_sysroot()
    nas_conf = os.path.join(SYSROOT, "etc", "default", "nas.conf")
    nas_orig = open(nas_conf, "rb").read()
    dst_img = os.path.join(SYSROOT, "mnt", "l2bootstrap.img")
    shutil.copy2(IMG, dst_img)
    ok = True
    try:
        r = subprocess.run(
            [os.path.join(HERE, "sandbox.sh"), SYSROOT,
             "-E", "LD_PRELOAD=/usr/lib/libfakemtd.so",
             "/usr/sbin/fwupdate", "fwupdate", "/mnt/l2bootstrap.img"],
            cwd=SIM, capture_output=True, text=True, timeout=600)
        print("fwupdate exit:", r.returncode)
        if r.returncode != 0:
            print(r.stdout)
            print(r.stderr)
            return 1

        bz = open(os.path.join(BOOT, "bzImage"), "rb").read()
        initr = open(os.path.join(BOOT, "initramfs.cpio.gz"), "rb").read()
        builtin = open(os.path.join(EXTRACTED, "builtin.tgz"), "rb").read()
        ksize, isize = len(bz), len(initr)
        koff, roff = KERNEL_OFF, KERNEL_OFF + ksize

        flash = open(os.path.join(SYSROOT, "dev", "mtd0"), "rb").read()
        entries = l2update.parse_entries(flash[MFH_OFF:MFH_OFF + mfhtool.RAW_SIZE])
        got = {e["type"]: (e["offset"], e["size"]) for e in entries}
        want = {
            0x0E: (BP, 0x80000),
            0x15: (SCRIPT_OFF, 0xAA),
            0x07: (koff, ksize),
            0x0B: (roff, isize),
        }
        for ty, pair in want.items():
            if got.get(ty) != pair:
                print(f"FAIL entry type 0x{ty:x}: want {tuple(hex(x) for x in pair)} got {got.get(ty)}")
                ok = False
        print("MFH kernel:", hex(koff), hex(ksize), "ramdisk:", hex(roff), hex(isize))

        # autoscript generated from the new MFH entries
        script = (
            f"spi_flash rd 0x{koff:08x} 0x00200000 0x{ksize:08x}\x00"
            f"spi_flash rd 0x{roff:08x} 0x02000000 0x{isize:08x}\x00"
            "bootflash\x00"
        ).encode()
        if flash[SCRIPT_OFF:SCRIPT_OFF + len(script)] != script:
            print("FAIL autoscript mismatch")
            print(flash[SCRIPT_OFF:SCRIPT_OFF + len(script)])
            print(script)
            ok = False
        else:
            print("autoscript:", script.replace(b"\x00", b" | ").decode())

        # sysparam/bootprop block at bl_params + 0x5000
        sp = flash[BP + 0x5000:BP + 0x5000 + 0x3C]
        fields = struct.unpack_from("<7I", sp, 0)
        kc = fwimg.posix_cksum(bz)[0]
        ic = fwimg.posix_cksum(initr)[0]
        bc = fwimg.posix_cksum(builtin)[0]
        exp = (0x200000, ksize, 0x2000000, isize, kc, ic, bc)
        if fields != exp:
            print("FAIL sysparam fields mismatch")
            print(" got: ", [hex(x) for x in fields])
            print(" want:", [hex(x) for x in exp])
            ok = False
        else:
            print("sysparam:", [hex(x) for x in fields])
        if b"3.6.0.RAAA" not in sp:
            print("FAIL version string missing in sysparam")
            ok = False

        if flash[koff:koff + ksize] != bz:
            print("FAIL kernel payload mismatch")
            ok = False
        if flash[roff:roff + isize] != initr:
            print("FAIL initramfs payload mismatch")
            ok = False
    finally:
        with open(nas_conf, "wb") as f:
            f.write(nas_orig)
        if os.path.exists(dst_img):
            os.unlink(dst_img)
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
