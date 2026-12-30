#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""parse_serial_dump.py - reconstruct a 16 MB SPI flash dump from a serial log.

Offline helper for the read-only dump procedure in
docs/serial-console/NEXT-STEPS.md.  It expects a log captured from the inverted
console containing a base64(gzip(/dev/mtd0)) payload between the markers:

    ___DUMP_BEGIN___
    ...base64...
    ___DUMP_END___

The log may contain PowerShell tool artifacts (`<TX:13>` markers), task
gap lines (`===== [gap ...] =====`, legacy `[lacuna ...]`), prompt/echo text outside the
markers, CR/LF differences, etc.  The largest marker-delimited block is used.

Usage:
  parse_serial_dump.py <session-log> [--out flash.bin] [--size 16777216]

After gunzip the script verifies the dump size, prints SHA-256/MD5 and, when
the size is 16 MB, parses the MFH at flash offset 0x80000 (if mfhtool.py is
available).  It never touches hardware or any /dev node.
"""
import argparse
import base64
import gzip
import hashlib
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

BEGIN = "___DUMP_BEGIN___"
END = "___DUMP_END___"


def extract_candidate(log_text: str) -> str:
    # drop PowerShell tool TX markers; they are not part of console output
    text = re.sub(r"<TX:\d+>", "", log_text)
    # normalize CR so marker matching is simple
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    starts = [m.start() + len(BEGIN) for m in re.finditer(re.escape(BEGIN), text)]
    ends = [m.start() for m in re.finditer(re.escape(END), text)]
    best = ""
    for s in starts:
        for e in ends:
            if e > s and e - s > len(best):
                best = text[s:e]
    if not best:
        raise SystemExit("error: markers ___DUMP_BEGIN___ / ___DUMP_END___ not found")
    return best


def clean_base64(payload: str) -> str:
    lines = []
    for line in payload.splitlines():
        if line.startswith("===== [gap") or line.startswith("===== [lacuna"):
            continue
        # remove any prompt/banner lines? Keep only lines whose content is
        # whitespace or base64 alphabet; terminal line wrapping may split lines.
        lines.append(line)
    joined = "".join(lines)
    joined = re.sub(r"\s+", "", joined)
    # base64 output from busybox only uses these chars; punctuation usually
    # means prompt/echo leaked into the block.
    bad = sorted(set(joined) - set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="))
    if bad:
        raise SystemExit(
            "error: non-base64 characters inside marker block: "
            + "".join(repr(c) for c in bad[:20])
        )
    if len(joined) % 4 != 0:
        raise SystemExit(f"error: base64 length {len(joined)} is not a multiple of 4")
    return joined


def main() -> None:
    ap = argparse.ArgumentParser(description="decode serial flash dump log")
    ap.add_argument("log", help="session log file (text)")
    ap.add_argument("--out", help="write reconstructed flash image here")
    ap.add_argument("--size", type=lambda x: int(x, 0), default=16 * 1024 * 1024)
    ap.add_argument("--allow-other-size", action="store_true",
                    help="accept a dump whose size differs from --size")
    args = ap.parse_args()

    raw_log = open(args.log, "rb").read()
    # PowerShell logs are UTF-8 (with or without BOM); fall back to latin-1
    try:
        text = raw_log.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = raw_log.decode("latin-1")

    payload = extract_candidate(text)
    b64 = clean_base64(payload)
    print(f"marker block: {len(payload)} chars, base64: {len(b64)} chars")
    try:
        gz = base64.b64decode(b64, validate=True)
    except Exception as e:  # noqa: BLE001
        raise SystemExit(f"error: base64 decode failed: {e}")
    print(f"gzip stream: {len(gz)} bytes")
    try:
        flash = gzip.decompress(gz)
    except Exception as e:  # noqa: BLE001
        raise SystemExit(
            f"error: gzip decompress failed: {e} "
            "(serial corruption/lost samples? recapture the dump)"
        )
    if not args.allow_other_size and len(flash) != args.size:
        raise SystemExit(
            f"error: decoded size {len(flash)} != expected {args.size} "
            "(use --allow-other-size only for partial tests)"
        )
    print(f"flash size: {len(flash)} bytes (0x{len(flash):x})")
    print("sha256:", hashlib.sha256(flash).hexdigest())
    print("md5:   ", hashlib.md5(flash).hexdigest())
    if args.out:
        with open(args.out, "wb") as f:
            f.write(flash)
        print("written:", args.out)

    if len(flash) >= 0x80800:
        try:
            import mfhtool
            res = mfhtool.verify_all(flash, 0x80000)
            print("--- MFH @ 0x80000 ---")
            print(mfhtool.format_summary(res))
        except Exception as e:  # noqa: BLE001
            print(f"MFH parse warning: {e}")


if __name__ == "__main__":
    main()
