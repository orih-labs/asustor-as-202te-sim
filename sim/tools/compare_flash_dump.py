#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""compare_flash_dump.py — compare the verified factory flash dump with the official .img.

Usage: compare_flash_dump.py <flash_dump.bin|.gz> <official.img> [extract_dir]

- prints dump md5/size
- extracts the official .img payload via fwimg (tar after 20 header lines)
- matches extracted files against the flash regions by size:
    kernel    0x27C730 bytes @ flash 0x170AAE
    initramfs 0xC12278 bytes @ flash 0x3ED1DE
- byte-compares and prints identical/diff summary (first mismatch offset)
- parses the bootprop u32s at 0x80184 (kernel flash off), 0x80188 (kernel size),
  0x801a8 (initramfs size) and the second copy at 0xb65f4/f8/fc
- checks for MFH magic DEADD00D (both byte orders)
"""
import gzip
import hashlib
import io
import os
import struct
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fwimg  # noqa: E402

FLASH_SIZE = 16 * 1024 * 1024
KERNEL_OFF, KERNEL_SIZE = 0x170AAE, 0x27C730
INITRAMFS_OFF, INITRAMFS_SIZE = 0x3ED1DE, 0xC12278

BOOTPROPS = [(0x080184, "kernel flash off"), (0x080188, "kernel size"),
             (0x0801a8, "initramfs size"), (0x0B65F4, "kernel flash off (copy2)"),
             (0x0B65F8, "kernel size (copy2)"), (0x0B65FC, "initramfs size (copy2)")]


def load_dump(path: str) -> bytes:
    data = open(path, "rb").read()
    if path.endswith(".gz") or data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    if len(data) != FLASH_SIZE:
        print(f"WARN: dump size {len(data)} != {FLASH_SIZE}")
    print(f"dump: {path} {len(data)} bytes md5={hashlib.md5(data).hexdigest()}")
    return data


def find_mfh(data: bytes) -> None:
    hits = []
    for off in range(0, FLASH_SIZE - 4):
        if data[off] == 0xDE and data[off + 1] == 0xAD and data[off + 2] == 0x00 and data[off + 3] == 0x0D:
            hits.append(off)
        elif data[off] == 0x0D and data[off + 1] == 0x00 and data[off + 2] == 0xAD and data[off + 3] == 0xDE:
            hits.append(off)
    print(f"MFH magic DEADD00D occurrences: {len(hits)}"
          + ("" if not hits else " @ " + ", ".join(hex(h) for h in hits[:12])))


def extract_img(img_path: str, outdir: str):
    fields = fwimg.extract(img_path, outdir)
    print("img header:", {k: v for k, v in fields.items() if k in ("version", "model", "kernel_skip")})
    files = {}
    for root, _dirs, names in os.walk(outdir):
        for n in names:
            p = os.path.join(root, n)
            files[n] = p
    return files


def best_match(files: dict, size: int, flash: bytes, off: int, label: str) -> None:
    cands = [n for n, p in files.items() if os.path.getsize(p) == size]
    if not cands:
        print(f"{label}: NO extracted file with size {size} (0x{size:x}) — files: "
              + ", ".join(f"{n}:{os.path.getsize(p)}" for n, p in sorted(files.items())))
        return
    for name in cands:
        data = open(files[name], "rb").read()
        region = flash[off:off + size]
        if data == region:
            print(f"{label}: flash[{hex(off)}:+{hex(size)}] == extracted '{name}' — IDENTICAL")
            return
        diff = next((i for i in range(size) if data[i] != region[i]), None)
        ndiff = sum(1 for a, b in zip(data, region) if a != b)
        print(f"{label}: flash[{hex(off)}:+{hex(size)}] vs '{name}': DIFFERS "
              f"({ndiff} bytes differ, first @ +{hex(diff) if diff is not None else '?'})")
        if diff is not None and diff < 64:
            print(f"   img  : {data[max(0,diff-8):diff+16].hex()}")
            print(f"   flash: {region[max(0,diff-8):diff+16].hex()}")


def main() -> None:
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(2)
    dump = load_dump(sys.argv[1])
    outdir = sys.argv[3] if len(sys.argv) > 3 else os.path.join(tempfile.gettempdir(), "img_extract")
    files = extract_img(sys.argv[2], outdir)
    print(f"extracted {len(files)} files to {outdir}")
    find_mfh(dump)
    best_match(files, KERNEL_SIZE, dump, KERNEL_OFF, "kernel")
    best_match(files, INITRAMFS_SIZE, dump, INITRAMFS_OFF, "initramfs")
    print("bootprop:")
    for off, label in BOOTPROPS:
        v = struct.unpack_from("<I", dump, off)[0]
        print(f"  {hex(off)} {label}: 0x{v:08x}")


if __name__ == "__main__":
    main()
