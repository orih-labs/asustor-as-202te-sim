#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Reconstruct the CEFDK runtime memory image from the flash dump.

The S1 stage (loaded at vma 0xF0000) contains a segment load table at
vma 0xFC88C (flash file offset 0xC88C) of 16-byte records
{tag, dst_vma, src_flash, size}, terminated by all-zero record. The S1
loader (loop at vma 0xF00A0) copies each record's flash source to the RAM
destination. The table recovered from the verified AS-202TE dump:

    {tag=5, dst=0xC0000, src=0x10000, size=0x30000}   helpers/libc
    {tag=6, dst=0x800000, src=0x40000, size=0x3F000}  shell (commands)
    {tag=0, ...}                                      terminator

Together with S1 itself at 0xF0000 (flash file 0..0x10000) this yields
the memory layout the emulator must load.

Usage:
  python3 sim/cefdk_runtime.py [--dump local-runs/mtd0.bin]
                              [--out out/cefdk-runtime]
"""
import argparse
import hashlib
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
DEFAULT_DUMP = os.path.join(ROOT, "local-runs", "mtd0.bin")

S1_VMA = 0xF0000
S1_FILE_OFF = 0x0
S1_SIZE = 0x10000
SEG_TABLE_FILE_OFF = 0xC88C


def parse_table(dump: bytes):
    """Parse the 16-byte {tag, dst, src, size} load table records."""
    segs = []
    off = SEG_TABLE_FILE_OFF
    while off + 16 <= len(dump):
        tag, dst, src, size = struct.unpack_from("<4I", dump, off)
        if tag == 0 and dst == 0 and src == 0 and size == 0:
            break
        if not (0 < size <= 0x100000):
            break
        segs.append({"tag": tag, "vma": dst, "flash_off": src, "size": size})
        off += 16
    return segs


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dump", default=DEFAULT_DUMP)
    ap.add_argument("--out", default=os.path.join(ROOT, "out", "cefdk-runtime"))
    args = ap.parse_args()

    if not os.path.isfile(args.dump):
        print(f"RESULT: SKIP (no flash dump at {args.dump})")
        return
    dump = open(args.dump, "rb").read()
    segs = parse_table(dump)

    segments = [{"name": "s1", "tag": None, "vma": S1_VMA,
                 "flash_off": S1_FILE_OFF, "size": S1_SIZE}]
    names = {5: "helpers", 6: "shell"}
    for s in segs:
        s["name"] = names.get(s["tag"], f"seg{s['tag']}")
        segments.append(s)

    os.makedirs(args.out, exist_ok=True)
    memmap = {"image": os.path.basename(args.dump), "segments": []}
    for s in segments:
        data = dump[s["flash_off"]:s["flash_off"] + s["size"]]
        if len(data) != s["size"]:
            sys.exit(f"segment {s['name']} source out of range")
        path = os.path.join(args.out, f"{s['name']}-0x{s['vma']:x}.bin")
        with open(path, "wb") as f:
            f.write(data)
        rec = {k: s[k] for k in ("name", "vma", "flash_off", "size")}
        rec["file"] = os.path.basename(path)
        rec["sha256"] = hashlib.sha256(data).hexdigest()
        memmap["segments"].append(rec)
        print(f"{s['name']:8s} vma 0x{s['vma']:07x} <- flash 0x{s['flash_off']:06x} "
              f"size 0x{s['size']:06x}  ({len(data)} bytes)")
    with open(os.path.join(args.out, "memmap.json"), "w") as f:
        json.dump(memmap, f, indent=2)

    # ---- validation: known addresses must resolve inside the loaded layout ----
    def read_vma(vma, n):
        for s in segments:
            if s["vma"] <= vma < s["vma"] + s["size"]:
                d = open(os.path.join(args.out, s["file"]), "rb").read() \
                    if "file" in s else dump[s["flash_off"]:s["flash_off"] + s["size"]]
                o = vma - s["vma"]
                return d[o:o + n]
        return None

    # re-read segment files for the checks
    for rec in memmap["segments"]:
        s = next(x for x in segments if x["name"] == rec["name"])
        s["file"] = rec["file"]
    checks = [
        (0xFC68B, b"\nVERIFY_S2: FAIL", "S1 string at base 0xF0000"),
        (0x813EEF, b"\x55\xb9\x03\x00\x00\x00\x89\xe5", "spi_flash handler in shell segment"),
        (0x82B2C1, b"spi_flash\x00", "spi_flash name string in shell segment"),
        (0xEB139, b"\x55\x89\xe5", "helper function called by the shell handler"),
        (0xFC88C, struct.pack("<I", 5), "load table itself (S1)"),
    ]
    ok = True
    for vma, want, what in checks:
        got = read_vma(vma, len(want))
        good = got == want
        print(f"  check 0x{vma:06x}: {'OK' if good else 'MISMATCH'} - {what}")
        if not good:
            print(f"    want {want!r} got {got!r}")
            ok = False

    if ok:
        print(f"RESULT: PASS (CEFDK runtime image reconstructed into {args.out}; "
              f"{len(segments)} segments)")
    else:
        print("RESULT: FAIL")
        sys.exit(1)


if __name__ == "__main__":
    main()
