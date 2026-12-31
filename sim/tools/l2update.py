#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""l2update.py - end-to-end L2 test of the REAL fwupdate update flow.

Runs the real i386 /usr/sbin/fwupdate (ADM 3.5.9.RWM1) with:

  * a 16 MB fake /dev/mtd0 backed by a regular file,
  * the freestanding i386 LD_PRELOAD MTD ioctl shim (libfakemtd.so),
  * a reconstructed signed MFH at flash offset 0x80000 (see mfhtool.py),
  * a fake /proc/socinfo so libmfh signs the rewritten MFH as CE5300,
  * a custom 3.6.0.RAAA image with the official kernel/initramfs payloads.

The update must exit 0 and leave a flash image whose MFH entries, autoscript,
sysparam block, kernel and initramfs match the offsets observed in the real
serial boot log (kernel 0x170aae, ramdisk 0x3ed1de, bl_params 0xb15f0).

Everything happens inside sim/sysroot_update (gitignored).  No hardware, no
real /dev/mtd*, no serial port is touched.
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
OFFICIAL = os.path.join(ROOT, "X86_3.5.9.RWM1.img")
EXTRACTED = os.path.join(ROOT, "extracted")
FLAKE = os.path.join(SIM, "mtdmock", "libfakemtd.so")
FLASH_SIZE = 16 * 1024 * 1024
MFH_OFF = 0x80000

sys.path.insert(0, HERE)
import fwimg  # noqa: E402
import mfhtool  # noqa: E402


def die(msg):
    print("FAIL:", msg)
    sys.exit(1)


def md5_bytes(data: bytes) -> str:
    return hashlib.md5(data).hexdigest()


def prepare_sysroot():
    for p in (SYSROOT, OFFICIAL, EXTRACTED):
        if not os.path.exists(p):
            die(f"missing prerequisite: {p}")
    # build/refresh the i386 MTD mock
    subprocess.run([os.path.join(ROOT, "scripts", "build_mtdmock.sh")], check=True,
                   stdout=subprocess.DEVNULL)
    shutil.copy2(FLAKE, os.path.join(SYSROOT, "usr", "lib", "libfakemtd.so"))
    # fake sysfs entry used by detect_mtd_dev_node()
    mtd_sys = os.path.join(SYSROOT, "sys", "class", "mtd", "mtd0")
    os.makedirs(mtd_sys, exist_ok=True)
    with open(os.path.join(mtd_sys, "name"), "w") as f:
        f.write("s25fl129p1\n")
    # fake /proc/socinfo: pal_get_soc_info() splits on ':' and uses tokens
    # 2/4/6 as the three atoi() fields; field[1] == 4 selects CE5300 signing.
    os.makedirs(os.path.join(SYSROOT, "proc"), exist_ok=True)
    with open(os.path.join(SYSROOT, "proc", "socinfo"), "w") as f:
        f.write("soc:0:gen:4:step:4\n")
    os.makedirs(os.path.join(SYSROOT, "mnt"), exist_ok=True)
    os.makedirs(os.path.join(SYSROOT, "volmain", ".@tmp"), exist_ok=True)
    os.makedirs(os.path.join(SYSROOT, "dev"), exist_ok=True)
    # fresh 16 MB erased-looking flash with signed MFH at 0x80000
    with open(os.path.join(SYSROOT, "dev", "mtd0"), "wb") as f:
        f.write(b"\xff" * FLASH_SIZE)
    with open(os.path.join(SYSROOT, "dev", "mtd0"), "r+b") as f:
        f.seek(MFH_OFF)
        f.write(mfhtool.build_raw())
    # optionally seed the fake flash with the VERIFIED FACTORY DUMP (mtd0.bin):
    # runs the update on top of the real factory layout (signed MFH at
    # 0x80000, autoscript at 0x80800, CEFDK bootprop at 0x80170+)
    base = os.environ.get("SIM_FLASH_BASE")
    if base:
        if not os.path.exists(base):
            die(f"SIM_FLASH_BASE not found: {base}")
        data = open(base, "rb").read()
        if len(data) != FLASH_SIZE:
            die(f"SIM_FLASH_BASE dump size {len(data)} != {FLASH_SIZE}")
        with open(os.path.join(SYSROOT, "dev", "mtd0"), "r+b") as f:
            f.seek(0)
            f.write(data)
        print(f"SIM_FLASH_BASE: fake flash seeded from {base}")
        print(f"  factory bootprop 0x80170-0x80200 before update: {data[0x80170:0x80200].hex()}")
    # stale tmp files from previous experiments
    tmpd = os.path.join(SYSROOT, "volmain", ".@tmp")
    for name in os.listdir(tmpd):
        p = os.path.join(tmpd, name)
        if os.path.isdir(p):
            shutil.rmtree(p, ignore_errors=True)
        else:
            os.unlink(p)


def make_update_image(path: str):
    """Patch official image version to 3.6.0.RAAA and reseal header md5."""
    d = bytearray(open(OFFICIAL, "rb").read())
    for k, v in (("version", "3.6.0.RAAA"), ("base_version", "3.5.9.RWM1")):
        key = (k + "=").encode()
        i = d.find(key)
        if i < 0:
            die("header key not found: " + k)
        j = d.find(b"\n", i)
        d[i:j] = key + v.encode()
    dig = fwimg.compute_header_md5(bytes(d))
    i = d.find(b"md5sum=")
    d[i + 7:i + 7 + 32] = dig.encode()
    with open(path, "wb") as f:
        f.write(d)


def parse_entries(raw_mfh: bytes):
    res = mfhtool.verify_all(raw_mfh, 0)
    all_entries = []
    for c in range(4):
        info = res[f"copy{c}@+0x{c * 0x200:03X}"]
        if not info.get("present") or not info.get("signature_ok"):
            die(f"MFH copy {c} missing or bad signature: {info}")
        all_entries.extend(info["entries"])
    # libmfh sorts parsed entries ascending by flash offset
    all_entries.sort(key=lambda e: e["offset"])
    return all_entries


def main():
    prepare_sysroot()
    nas_conf = os.path.join(SYSROOT, "etc", "default", "nas.conf")
    nas_orig = open(nas_conf, "rb").read()
    img_arg = "/mnt/l2update.img"
    img_host = os.path.join(SYSROOT, "mnt", "l2update.img")
    if os.path.exists(img_host):
        os.unlink(img_host)
    make_update_image(img_host)

    ok = True
    try:
        r = subprocess.run(
            [os.path.join(HERE, "sandbox.sh"), SYSROOT,
             "-E", "LD_PRELOAD=/usr/lib/libfakemtd.so",
             "/usr/sbin/fwupdate", "fwupdate", img_arg],
            cwd=SIM, capture_output=True, text=True, timeout=600)
        print("fwupdate exit:", r.returncode)
        if r.stdout.strip():
            print("--- fwupdate stdout ---")
            print(r.stdout.strip())
        if r.stderr.strip():
            print("--- fwupdate stderr ---")
            print(r.stderr.strip())
        if r.returncode != 0:
            die(f"fwupdate returned {r.returncode}")

        flash = open(os.path.join(SYSROOT, "dev", "mtd0"), "rb").read()
        if len(flash) != FLASH_SIZE:
            die("fake flash size changed")
        if os.environ.get("SIM_FLASH_BASE"):
            print(f"  factory bootprop 0x80170-0x80200 after update: {flash[0x80170:0x80200].hex()}")

        raw_mfh = flash[MFH_OFF:MFH_OFF + mfhtool.RAW_SIZE]
        entries = parse_entries(raw_mfh)
        print("MFH entries after update:")
        for e in entries:
            print(f"  type=0x{e['type']:08x} ({e['type_name']:<11s}) "
                  f"off=0x{e['offset']:08x} size=0x{e['size']:08x} "
                  f"id={e['id']} label={e['label']!r}")
        if os.environ.get("SIM_FLASH_BASE"):
            # factory base: the existing script entry at 0x080800 is reused
            # (Mfh_Write_Autoscript scans the MFH for an existing script entry)
            want = {
                0x0E: (0x000B15F0, 0x00080000),
                0x15: (0x00080800, 0x00000800),
                0x07: (0x00170AAE, 0x0027C730),
                0x0B: (0x003ED1DE, 0x00C12278),
            }
        else:
            # synthetic (0xFF) base: no existing script entry, Mfh_Write_Autoscript
            # bumps past MFH/0x80000/0x80800 and appends after the kernel region
            want = {
                0x0E: (0x000B15F0, 0x00080000),
                0x15: (0x00170A04, 0x000000AA),
                0x07: (0x00170AAE, 0x0027C730),
                0x0B: (0x003ED1DE, 0x00C12278),
            }
        got = {e["type"]: (e["offset"], e["size"]) for e in entries}
        for ty, (off, size) in want.items():
            if got.get(ty) != (off, size):
                print(f"FAIL entry type 0x{ty:x}: want {(hex(off), hex(size))} got {got.get(ty)}")
                ok = False
        if not all(e["active"] for e in entries if e["type"] != mfhtool.EMPTY_TYPE):
            print("FAIL: inactive MFH entry after update")
            ok = False

        # Autoscript written by Mfh_Write_Autoscript (reused in place at 0x80800
        # on the factory base; appended at 0x170a04 on the synthetic base)
        script = (
            b"spi_flash rd 0x00170aae 0x00200000 0x0027c730\x00"
            b"spi_flash rd 0x003ed1de 0x02000000 0x00c12278\x00"
            b"bootflash\x00"
        )
        if os.environ.get("SIM_FLASH_BASE"):
            script_off = 0x00080800
        else:
            script_off = 0x00170A04
        got_script = flash[script_off:script_off + len(script)]
        if got_script != script:
            print("FAIL: autoscript mismatch at " + hex(script_off))
            print(" got:", got_script)
            ok = False
        else:
            print(f"autoscript at {hex(script_off)}: OK")

        # SysParam block written at bl_params + 0x5000 = 0xb65f0.
        sp = flash[0xB15F0 + 0x5000:0xB15F0 + 0x5000 + 0x3C]
        fields = struct.unpack_from("<7I", sp, 0)
        exp_fields = (
            0x00200000, 0x0027C730, 0x02000000, 0x00C12278,
            0xEA0BEA54, 0x84D2A85D, 0x61A19685,
        )
        if fields != exp_fields:
            print("FAIL: sysparam fields mismatch")
            print(" got: ", [hex(x) for x in fields])
            print(" want:", [hex(x) for x in exp_fields])
            ok = False
        else:
            print("sysparam at 0xb65f0: OK", [hex(x) for x in fields])
        if b"3.6.0.RAAA" not in sp:
            print("FAIL: version string 3.6.0.RAAA missing from sysparam")
            ok = False

        # Kernel and initramfs payloads written at the reconstructed offsets.
        bz = open(os.path.join(EXTRACTED, "bzImage"), "rb").read()
        initr = open(os.path.join(EXTRACTED, "initramfs"), "rb").read()
        if md5_bytes(flash[0x170AAE:0x170AAE + len(bz)]) != md5_bytes(bz):
            print("FAIL: kernel payload mismatch")
            ok = False
        else:
            print(f"kernel payload at 0x170aae ({len(bz)} bytes): OK")
        if md5_bytes(flash[0x3ED1DE:0x3ED1DE + len(initr)]) != md5_bytes(initr):
            print("FAIL: ramdisk payload mismatch")
            ok = False
        else:
            print(f"ramdisk payload at 0x3ed1de ({len(initr)} bytes): OK")

        if not os.path.exists(img_host):
            print("update image removed by fwupdate: OK")
        else:
            print("NOTE: update image was not removed by fwupdate")
    finally:
        with open(nas_conf, "wb") as f:
            f.write(nas_orig)
        if os.path.exists(img_host):
            os.unlink(img_host)
    print("RESULT:", "PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
