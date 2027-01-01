#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Automated offline drill of the CEFDK recovery runbook via cefdk_sim.

Runs against a COPY of the factory flash image (never the original):

  1. rehearsal (read-only): ip set -> tftp get test64k.bin -> md5
     -> tftp get mtd0.bin -> md5(16 MiB) -> spi_flash rd + md5 read-back
  2. NOR trap demo: spi_flash wr over a non-erased area must warn
  3. restore drill: corrupt a copy of the flash (kernel region zeroed),
     tftp the backup, spi_flash wr (--wr-policy=erase), read-back + md5
     must equal the backup md5; the CEFDK region must stay byte-identical
  4. mfh list must show the real factory entries
"""
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SIM = os.path.join(ROOT, "sim", "cefdksim", "cefdk_sim.py")
SOURCE_FLASH = os.environ.get(
    "CEFDKSIM_FLASH", os.path.join(ROOT, "local-runs", "mtd0.bin"))

FACTORY_MD5 = "cd6b44232b43cbe78a68b49bb57b53ca"
CEFDK_REGION_MD5 = "ca14e2b7211282672a9ff6cad0c11155"

TEST64K_MD5 = hashlib.md5(b"\x00" * 65536).hexdigest()  # fcd6bcb5...


def run_sim(flash, tftp_dir, script, extra=()):
    cmd = [sys.executable, SIM, "--flash", flash, "--tftp-dir", tftp_dir, *extra]
    proc = subprocess.run(cmd, input="\n".join(script) + "\nexit\n",
                          capture_output=True, text=True, timeout=300)
    return proc


def md5_of_region(flash_path, off, size):
    with open(flash_path, "rb") as f:
        f.seek(off)
        return hashlib.md5(f.read(size)).hexdigest()


def expect(cond, msg):
    if not cond:
        print(f"RESULT: FAIL - {msg}")
        sys.exit(1)
    print(f"  ok: {msg}")


def main() -> None:
    if not os.path.isfile(SOURCE_FLASH):
        print(f"RESULT: SKIP (no factory flash at {SOURCE_FLASH})")
        return
    work = tempfile.mkdtemp(prefix="cefdksim-drill.")
    tftp = os.path.join(work, "tftp")
    os.makedirs(tftp)
    with open(os.path.join(tftp, "test64k.bin"), "wb") as f:
        f.write(b"\x00" * 65536)
    shutil.copy2(SOURCE_FLASH, os.path.join(tftp, "mtd0.bin"))

    # ---- 1. read-only rehearsal -------------------------------------------
    flash_a = os.path.join(work, "flash-rehearsal.bin")
    shutil.copy2(SOURCE_FLASH, flash_a)
    before = md5_of_region(flash_a, 0, 0x1000000)
    p = run_sim(flash_a, tftp, [
        "ip set 192.168.10.10 255.255.255.0 192.168.10.1",
        "tftp get 192.168.10.20 0x02000000 test64k.bin",
        "md5 0x02000000 0x10000",
        "tftp get 192.168.10.20 0x02000000 mtd0.bin",
        "md5 0x02000000 0x01000000",
        "spi_flash rd 0x00000000 0x02000000 0x01000000",
        "md5 0x02000000 0x01000000",
    ])
    expect(TEST64K_MD5 in p.stdout, f"test64k md5 == {TEST64K_MD5}")
    expect(FACTORY_MD5 in p.stdout, "backup md5 in RAM == factory md5")
    expect(p.stdout.count(FACTORY_MD5) == 2, "flash read-back md5 == factory md5")
    expect(md5_of_region(flash_a, 0, 0x1000000) == before, "flash untouched (read-only)")
    expect("successfully" in p.stdout, "spi_flash rd reports success")
    print("  rehearsal: PASS")

    # ---- 2. NOR trap (warn policy) ----------------------------------------
    flash_b = os.path.join(work, "flash-nortrap.bin")
    shutil.copy2(SOURCE_FLASH, flash_b)
    # put 0xff (data with 1s) in RAM: programming that over a non-erased
    # region needs 0->1 transitions, which NOR cannot do -> must warn.
    p = run_sim(flash_b, tftp, [
        "ord4 0x02000000 0xffffffff",
        "spi_flash wr 0x00170aae 0x02000000 0x1000",
    ], extra=("--wr-policy", "warn"))
    expect("WARNING" in p.stdout and "not erased" in p.stdout,
           "write (with 1-bits) over non-erased area warns about AND corruption")
    print("  NOR trap demo: PASS")

    # ---- 3. full restore drill (erase policy) ------------------------------
    flash_c = os.path.join(work, "flash-restore.bin")
    shutil.copy2(SOURCE_FLASH, flash_c)
    # simulate a failed update: kernel region destroyed
    with open(flash_c, "r+b") as f:
        f.seek(0x170aae)
        f.write(b"\x00" * 0x100000)
    cefdk_before = md5_of_region(flash_c, 0, 0x80000)
    p = run_sim(flash_c, tftp, [
        "tftp get 192.168.10.20 0x02000000 mtd0.bin",
        "md5 0x02000000 0x01000000",
        "spi_flash wr 0x00000000 0x02000000 0x01000000",
        "spi_flash rd 0x00000000 0x02000000 0x01000000",
        "md5 0x02000000 0x01000000",
    ], extra=("--wr-policy", "erase"))
    expect(FACTORY_MD5 in p.stdout, "restore: RAM backup md5 == factory")
    after_full = md5_of_region(flash_c, 0, 0x1000000)
    after_cefdk = md5_of_region(flash_c, 0, 0x80000)
    expect(after_full == FACTORY_MD5, "flash restored byte-identical to factory")
    expect(after_cefdk == cefdk_before == CEFDK_REGION_MD5,
           "CEFDK region untouched and matches the verified value")
    expect(p.stdout.count(FACTORY_MD5) == 2, "read-back md5 == factory md5")
    print("  restore drill: PASS")

    # ---- 4. mfh list against the real image --------------------------------
    p = run_sim(flash_a, tftp, ["mfh list"])
    for token in ("cefdk_s1", "cefdk_s2", "plat_params", "bootloader",
                  "bl_params", "splash", "kernel", "ramdisk"):
        expect(token in p.stdout, f"mfh list shows {token}")
    print("  mfh list: PASS")

    shutil.rmtree(work, ignore_errors=True)
    print("RESULT: PASS (CEFDK recovery runbook rehearsal + restore drill, offline)")


if __name__ == "__main__":
    main()
