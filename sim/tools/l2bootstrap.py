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
BASE = os.environ.get("SIM_FLASH_BASE")


def main():
    for p in (IMG, os.path.join(BOOT, "bzImage"), os.path.join(BOOT, "initramfs.cpio.gz"),
              os.path.join(EXTRACTED, "builtin.tgz")):
        if not os.path.exists(p):
            print("FAIL: missing", p)
            return 1
    if BASE and not os.path.exists(BASE):
        print("FAIL: SIM_FLASH_BASE not found:", BASE)
        return 1
    base = open(BASE, "rb").read() if BASE else None
    if base is not None and len(base) != FLASH_SIZE:
        print(f"FAIL: SIM_FLASH_BASE dump size {len(base)} != {FLASH_SIZE}")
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

        flash = open(os.path.join(SYSROOT, "dev", "mtd0"), "rb").read()
        base_ents = {}
        if base is not None:
            print(f"SIM_FLASH_BASE: {BASE}")
            print(f"  bootprop 0x80170-0x80200 before update: {base[0x80170:0x80200].hex()}")
            print(f"  bootprop 0x80170-0x80200 after update:  {flash[0x80170:0x80200].hex()}")
            base_ents = {e["type"]: (e["offset"], e["size"])
                         for e in l2update.parse_entries(
                             base[MFH_OFF:MFH_OFF + mfhtool.RAW_SIZE])}
        entries = l2update.parse_entries(flash[MFH_OFF:MFH_OFF + mfhtool.RAW_SIZE])
        got = {e["type"]: (e["offset"], e["size"]) for e in entries}
        # The script entry is reused in place when the base flash already has
        # one (factory layout: 0x80800/0x800); on a blank/synthetic flash
        # without a script entry fwupdate places it at SCRIPT_OFF.
        if 0x15 in base_ents:
            script_off, script_size = base_ents[0x15]
        else:
            script_off, script_size = SCRIPT_OFF, 0xAA
        want = {
            0x0E: (BP, 0x80000),
            0x15: (script_off, script_size),
        }
        for ty, pair in want.items():
            if got.get(ty) != pair:
                print(f"FAIL entry type 0x{ty:x}: want {tuple(hex(x) for x in pair)} got {got.get(ty)}")
                ok = False
        # kernel/ramdisk offsets are layout-dependent (they can move when the
        # base MFH has a different set of entries); verify them dynamically.
        koff, ksize_got = got.get(0x07, (0, 0))
        roff, isize_got = got.get(0x0B, (0, 0))
        if ksize_got != ksize:
            print(f"FAIL kernel entry size {ksize_got} != bzImage {ksize}")
            ok = False
        if isize_got != isize:
            print(f"FAIL ramdisk entry size {isize_got} != initramfs {isize}")
            ok = False
        print("MFH kernel:", hex(koff), hex(ksize_got),
              "ramdisk:", hex(roff), hex(isize_got))

        # autoscript generated from the new MFH entries
        script = (
            f"spi_flash rd 0x{koff:08x} 0x00200000 0x{ksize:08x}\x00"
            f"spi_flash rd 0x{roff:08x} 0x02000000 0x{isize:08x}\x00"
            "bootflash\x00"
        ).encode()
        if flash[script_off:script_off + len(script)] != script:
            print("FAIL autoscript mismatch at " + hex(script_off))
            print(" got :", flash[script_off:script_off + len(script)])
            print(" want:", script)
            ok = False
        else:
            print(f"autoscript at {hex(script_off)}:",
                  script.replace(b"\x00", b" | ").decode())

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
        if base is not None:
            cefd = flash[0:0x80000] == base[0:0x80000]
            print(f"CEFDK region 0x00000..0x80000 unchanged: {'OK' if cefd else 'CHANGED'}")
            if not cefd:
                ok = False
            changed = [(i, a, b) for i, (a, b) in enumerate(zip(base, flash)) if a != b]
            ranges = []
            if changed:
                start = prev = changed[0][0]
                for i, _a, _b in changed[1:]:
                    if i == prev + 1:
                        prev = i
                        continue
                    ranges.append((start, prev + 1))
                    start = prev = i
                ranges.append((start, prev + 1))
            # expected write areas over the base: MFH + script entry region,
            # the sysparam copy at 0xb65f0, and the kernel/ramdisk payload area
            # (spanning both the base and the updated payload placements).
            payload_ranges = []
            for ty in (0x07, 0x0B):
                for m in (base_ents, got):
                    if ty in m:
                        o, sz = m[ty]
                        payload_ranges.append((o, o + sz))
            plo = min(o for o, _ in payload_ranges)
            phi = max(e for _, e in payload_ranges)
            allowed = [(0x80000, 0x81000),
                       (BP + 0x5000, BP + 0x5000 + 0x110),
                       (plo, phi)]
            bad = [(lo, hi) for lo, hi in ranges
                   if not any(al <= lo and hi <= ah for al, ah in allowed)]
            print(f"changed bytes: {len(changed)} in {len(ranges)} ranges "
                  f"({ranges[0][0]:#09x}..{ranges[-1][1]:#09x})" if ranges else
                  "changed bytes: 0")
            if bad:
                print("FAIL: changes outside expected regions:")
                for lo, hi in bad[:16]:
                    print(f"  0x{lo:08x}-0x{hi:08x} ({hi - lo} bytes)")
                if len(bad) > 16:
                    print(f"  ... +{len(bad) - 16} more")
                ok = False
            else:
                print("all changed bytes inside expected regions: OK")
            post = os.path.join(ROOT, "local-runs", "post-bootstrap-flash.bin")
            os.makedirs(os.path.dirname(post), exist_ok=True)
            with open(post, "wb") as f:
                f.write(flash)
            print(f"post-bootstrap flash written: {post}")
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
