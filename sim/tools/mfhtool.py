#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""mfhtool.py - CEFDK Master Flash Header (MFH) parser / builder / signer.

Format reverse engineered from libmfh.so (ADM 3.5.9.RWM1, i386) and confirmed
against the real fwupdate update flow under the L2 sandbox:

  Four redundant 0x200-byte copies live at flash offset 0x80000
  (+0x000, +0x200, +0x400, +0x600).  Each copy starts with a 0x14-byte header:

    +0x00 u32  present marker (1)
    +0x04 u32  reserved / 0
    +0x08 u32  absolute flash address of the next copy (0x80200, 0x80400,
               0x80600, 0); filled by set_mfh_next_header_block_pointers()
    +0x0c u32  number of 32-byte entries stored in this copy
    +0x10 u32  number of u32 boot-priority indices stored before the entries
    +0x14      u32 boot_list[boot_count], then count * 32-byte entries

  Entry (32 bytes):
    +0x00 u32  type  (see TYPE_NAMES; 0xffffffff = trailing free slot)
    +0x04 u32  id / instance (0 for the normal active item; 1+ for backups)
    +0x08 u32  flags/active: 0x80000000 = active ("YES"), >=0 = inactive
    +0x0c u32  flash offset
    +0x10 u32  size in bytes
    +0x14 12B  label (NUL padded/terminated; may be empty)

  At +0x1e0..+0x200 of every copy: SHA-256 of the first 0x1e0 bytes
  (sign_mfh_block_CE5300 / verify_mfh_signature_CE5300).  NO RSA: the signature
  is a plain hash, so a modified copy can be re-signed by us.

  Cross-check against openHC (The1TrueJoe/openHC, same Intel CE5300 SoC,
  2027-01-01): their live CE5300 tables (EA1 clean, EA3 stock/script-on) and
  their CEFDK `mfh add script` byte-for-byte reproduction are all consistent
  with this layout.  Their mfh.rs frames each item shifted 8 bytes later
  (items at 0x20, fields flags/off/size/0/0/0/type/0, calling type 0x15 the
  previous item's "kernel type" and item type 0 the terminator).  Because the
  real entry starts 8 bytes before that frame, their "type" field lands on the
  NEXT entry's real type byte; appending an item with type 0x15 produces the
  exact same bytes as our format.  Verified: their EA1 append-script test hash
  b817c784... is reproduced byte-for-byte by append_script() below.  Keep our
  layout: type is entry+0x00 (0x15 = script, 0x07 = kernel), flags at +0x08.
  CEFDK validates the SHA-256 before serial init, so an edited copy that is
  not re-signed can hang the board before any shell/recovery prompt.

  Note: 0xDEADD00D is the *empty slot sentinel* used by libmfh's in-memory
  parsed entry list (convert_from_mfh/init_flash_items_list), not the raw
  header magic.  Raw first dword is 1 per copy.

Usage:
  mfhtool.py verify  <dump|raw-mfh> [base_offset]   # parse + verify signatures
  mfhtool.py show    <dump|raw-mfh> [base_offset]   # human-readable dump
  mfhtool.py resign  <in> <out> [index|all] [base]  # recompute SHA-256 copy(ies)
  mfhtool.py build   <out.mfh> [base_offset]        # build synthetic AS-202TE MFH
  mfhtool.py selftest                               # round-trip test

This tool never touches hardware; <base_offset> defaults to 0 (the 0x80000
flash offset is applied when injecting the 0x800-byte blob into a dump).
"""
import hashlib
import struct
import sys

COPY_SIZE = 0x200
HDR_SIZE = 0x14
SIG_OFF = 0x1E0
SIG_LEN = 32
ENTRY_SIZE = 0x20
ENTRY_FMT = "<IIIII12s"
COPIES = 4
RAW_SIZE = COPY_SIZE * COPIES
MFH_FLASH_BASE = 0x80000
ACTIVE_FLAG = 0x80000000
EMPTY_TYPE = 0xFFFFFFFF
TYPE_SCRIPT = 0x15
TYPE_KERNEL = 0x07
TYPE_RAMDISK = 0x0B

TYPE_NAMES = {
    0x00: "cefdk_s1",
    0x01: "cefdk_s1h",
    0x02: "cefdk_s2",
    0x03: "cefdk_s2h",
    0x04: "cefdk_params",
    0x05: "plat_params",
    0x06: "bootloader",
    0x07: "kernel",
    0x08: "splash",
    0x09: "manifest",
    0x0A: "sec_fw",
    0x0B: "ramdisk",
    0x0E: "bl_params",
    0x10: "uc8051_fw",
    0x15: "script",
    0x16: "cefdk_s3",
    0x17: "cefdk_s3h",
    0xFFFFFFFF: "free",
}

# Reconstructed layout of the AS-202TE ADM 3.5.9.RWM1 flash (from serial boot
# log offsets + real libmfh/fwupdate behavior).  Only entries confirmed by the
# boot log / sandbox simulation are listed; the holes 0x80800..0xb15f0 and
# 0x1315f0..0x170a04 contain other ASUSTOR entries not needed here.
AS202TE_DEFAULT_ENTRIES = [
    # type, id, flags, offset, size, label
    (0x0E, 0, ACTIVE_FLAG, 0x000B15F0, 0x00080000, "bl_params"),
    (0x15, 0, ACTIVE_FLAG, 0x00170A04, 0x000000AA, "script"),
    (0x07, 0, ACTIVE_FLAG, 0x00170AAE, 0x0027C730, "kernel"),
    (0x0B, 0, ACTIVE_FLAG, 0x003ED1DE, 0x00C12278, "ramdisk"),
    (EMPTY_TYPE, 0, ACTIVE_FLAG, 0x01000000, 0, ""),
]


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def parse_entries(block: bytes, copy_index: int):
    if len(block) < COPY_SIZE:
        raise ValueError("short MFH copy")
    h0, h1, nxt, count, boot_count = struct.unpack_from("<5I", block, 0)
    if h0 != 1:
        return {
            "present": False,
            "raw_h0": h0,
            "entries": [],
        }
    if count > 50 or boot_count > 50:
        return {
            "present": True,
            "raw_h0": h0,
            "error": f"implausible count={count} boot_count={boot_count}",
            "entries": [],
        }
    boot_list = list(struct.unpack_from(f"<{boot_count}I", block, HDR_SIZE)) if boot_count else []
    pos = HDR_SIZE + boot_count * 4
    entries = []
    for i in range(count):
        if pos + ENTRY_SIZE > SIG_OFF:
            return {
                "present": True, "raw_h0": h0, "error": "entries overlap signature",
                "entries": entries,
            }
        ty, ident, flags, off, size, label = struct.unpack_from(ENTRY_FMT, block, pos)
        entries.append({
            "type": ty,
            "type_name": TYPE_NAMES.get(ty, f"type_{ty:02x}"),
            "id": ident,
            "flags": flags,
            "active": bool(flags & ACTIVE_FLAG),
            "offset": off,
            "size": size,
            "label": label.split(b"\0", 1)[0].decode("ascii", "replace"),
        })
        pos += ENTRY_SIZE
    stored = block[SIG_OFF:SIG_OFF + SIG_LEN]
    return {
        "present": True,
        "raw_h0": h0,
        "reserved": h1,
        "next": nxt,
        "count": count,
        "boot_count": boot_count,
        "boot_list": boot_list,
        "entries": entries,
        "signature_ok": sha256(block[:SIG_OFF]) == stored,
        "sig_stored": stored.hex(),
        "sig_calc": sha256(block[:SIG_OFF]).hex(),
    }


def verify_all(data: bytes, base: int = 0):
    out = {}
    for i in range(COPIES):
        blk = data[base + i * COPY_SIZE: base + (i + 1) * COPY_SIZE]
        blk = blk.ljust(COPY_SIZE, b"\xff")
        out[f"copy{i}@+0x{i * COPY_SIZE:03X}"] = parse_entries(blk, i)
    return out


def _pack_copy(entries, next_addr: int, boot_list=(), base: int = MFH_FLASH_BASE) -> bytes:
    """Build one signed 0x200-byte MFH copy."""
    cnt = len(entries)
    if cnt > 14:
        raise ValueError("too many entries for one MFH copy")
    body = bytearray(SIG_OFF)
    struct.pack_into("<5I", body, 0, 1, 0, next_addr, cnt, len(boot_list))
    pos = HDR_SIZE
    for idx in boot_list:
        struct.pack_into("<I", body, pos, idx)
        pos += 4
    for ty, ident, flags, off, size, label in entries:
        if isinstance(label, str):
            label = label.encode("ascii", "replace")
        label = label[:12].ljust(12, b"\0")
        struct.pack_into(ENTRY_FMT, body, pos, ty, ident, flags, off, size, label)
        pos += ENTRY_SIZE
    return bytes(body) + sha256(bytes(body))


def build_raw(entries=None, flash_base: int = MFH_FLASH_BASE) -> bytes:
    """Build a complete 0x800-byte signed MFH blob (4 copies)."""
    if entries is None:
        entries = AS202TE_DEFAULT_ENTRIES
    # convert_to_mfh stores the trailing 0xffffffff free marker first, then
    # the real entries; keep that ordering for realism.
    ordered = [e for e in entries if e[0] == EMPTY_TYPE] + \
              [e for e in entries if e[0] != EMPTY_TYPE]
    if len(ordered) > 14:
        raise ValueError("too many entries for the first MFH copy")
    out = bytearray(RAW_SIZE)
    for c in range(COPIES):
        if c == 0:
            ents = ordered
        else:
            ents = []
        next_addr = flash_base + (c + 1) * COPY_SIZE if c < COPIES - 1 else 0
        blk = _pack_copy(ents, next_addr, [], base=flash_base)
        out[c * COPY_SIZE:(c + 1) * COPY_SIZE] = blk
    return bytes(out)


def resign(data: bytes, index, base: int = 0) -> bytes:
    """Recompute SHA-256 for copy `index` (or 'all'/None for every copy)."""
    out = bytearray(data)
    if index in (None, "all"):
        idxs = range(COPIES)
    else:
        idxs = [int(index)]
    for i in idxs:
        off = base + i * COPY_SIZE
        blk = bytearray(out[off:off + COPY_SIZE].ljust(COPY_SIZE, b"\0"))
        blk[SIG_OFF:SIG_OFF + SIG_LEN] = sha256(bytes(blk[:SIG_OFF]))
        out[off:off + COPY_SIZE] = blk
    return bytes(out)


def append_script(data: bytes, content_off: int, content_len: int,
                  copy_index: int = 0, base: int = 0) -> bytes:
    """Append a script (type 0x15) entry to one MFH copy and re-sign it.

    `data` is a raw 0x800 MFH blob or a full flash image with the MFH at
    `base`; `copy_index` selects one of the four 0x200 copies.  The new entry
    is placed after the existing entries (before the SHA-256 at 0x1e0), the
    count is incremented and the copy is re-signed.  Same byte effect as the
    real CEFDK `mfh add script`.
    """
    out = bytearray(data)
    off = base + copy_index * COPY_SIZE
    h0, _h1, _nxt, count, boot_count = struct.unpack_from("<5I", out, off)
    if h0 != 1:
        raise ValueError(f"MFH copy {copy_index} not present")
    pos = off + HDR_SIZE + boot_count * 4 + count * ENTRY_SIZE
    if pos + ENTRY_SIZE > off + SIG_OFF:
        raise ValueError("MFH copy has no room for another entry")
    if count >= 50 or boot_count > 50:
        raise ValueError("implausible MFH counts")
    struct.pack_into(ENTRY_FMT, out, pos, TYPE_SCRIPT, 0, ACTIVE_FLAG,
                     content_off, content_len, b"\0" * 12)
    struct.pack_into("<I", out, off + 0x0C, count + 1)
    out[off + SIG_OFF:off + SIG_OFF + SIG_LEN] = \
        sha256(bytes(out[off:off + SIG_OFF]))
    return bytes(out)


def remove_last_script(data: bytes, copy_index: int = 0,
                       base: int = 0) -> bytes:
    """Remove a trailing script entry (inverse of append_script)."""
    out = bytearray(data)
    off = base + copy_index * COPY_SIZE
    h0, _h1, _nxt, count, boot_count = struct.unpack_from("<5I", out, off)
    if h0 != 1 or count == 0:
        raise ValueError(f"MFH copy {copy_index} has no entries")
    pos = off + HDR_SIZE + boot_count * 4 + (count - 1) * ENTRY_SIZE
    ty, _ident, _flags, _off, _size, _label = struct.unpack_from(ENTRY_FMT,
                                                                 out, pos)
    if ty != TYPE_SCRIPT:
        raise ValueError("last MFH entry is not a script entry")
    out[pos:pos + ENTRY_SIZE] = b"\0" * ENTRY_SIZE
    struct.pack_into("<I", out, off + 0x0C, count - 1)
    out[off + SIG_OFF:off + SIG_OFF + SIG_LEN] = \
        sha256(bytes(out[off:off + SIG_OFF]))
    return bytes(out)


def format_summary(res) -> str:
    lines = []
    for key, info in res.items():
        if not info.get("present"):
            lines.append(f"{key}: NOT PRESENT (h0=0x{info.get('raw_h0', 0):08x})")
            continue
        if "error" in info:
            lines.append(f"{key}: ERROR {info['error']}")
            continue
        sig = "OK" if info.get("signature_ok") else "BAD"
        lines.append(
            f"{key}: next=0x{info['next']:08x} entries={info['count']} "
            f"boot_list={info['boot_count']} sig={sig}"
        )
        if info.get("boot_list"):
            lines.append(f"  boot_list: {info['boot_list']}")
        for e in info["entries"]:
            lines.append(
                f"  type=0x{e['type']:08x} ({e['type_name']:<11s}) id={e['id']} "
                f"active={'yes' if e['active'] else 'no '} "
                f"off=0x{e['offset']:08x} size=0x{e['size']:08x} "
                f"label={e['label']!r}"
            )
    return "\n".join(lines)


def selftest() -> bool:
    raw = build_raw()
    res = verify_all(raw)
    ok = all(r.get("present") and r.get("signature_ok") for r in res.values())
    # entry parsing sanity
    ents = res["copy0@+0x000"]["entries"]
    ok = ok and len(ents) == 5
    ok = ok and any(e["type"] == 0x07 and e["offset"] == 0x170AAE for e in ents)
    # corrupt copy 1, ensure verify catches it, re-sign and ensure it passes
    bad = bytearray(raw)
    bad[COPY_SIZE + 0x20] ^= 0xFF
    ok_bad = verify_all(bytes(bad))["copy1@+0x200"]["signature_ok"]
    fixed = resign(bytes(bad), 1)
    ok_fix = verify_all(fixed)["copy1@+0x200"]["signature_ok"]
    ok = ok and (not ok_bad) and ok_fix
    # append/remove a script entry (CEFDK `mfh add script` semantics):
    # entry starts at type 0x15, re-signs the copy, and remove restores it.
    added = append_script(raw, 0x90000, 0x100)
    a0 = verify_all(added)["copy0@+0x000"]
    ok_add = (a0.get("signature_ok") and a0.get("count") == len(ents) + 1
              and a0["entries"][-1]["type"] == TYPE_SCRIPT
              and a0["entries"][-1]["offset"] == 0x90000
              and a0["entries"][-1]["size"] == 0x100)
    ok_rm = remove_last_script(added) == raw
    ok = ok and ok_add and ok_rm
    # all four copies are present and signed after build_raw()
    ok = ok and all(r.get("signature_ok") for r in res.values())
    print("selftest:", "PASS" if ok else "FAIL")
    return bool(ok)


def _load(args, pos):
    with open(args[pos], "rb") as f:
        data = f.read()
    base = 0
    if len(args) > pos + 1:
        base = int(args[pos + 1], 0)
    return data, base


def main() -> None:
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    cmd = sys.argv[1]
    if cmd == "selftest":
        sys.exit(0 if selftest() else 1)
    if cmd == "verify" and len(sys.argv) >= 3:
        try:
            data, base = _load(sys.argv, 2)
        except Exception as e:  # noqa: BLE001
            print(f"error: {e}", file=sys.stderr)
            sys.exit(2)
        res = verify_all(data, base)
        print(format_summary(res))
        good = all(r.get("present") and r.get("signature_ok") for r in res.values())
        sys.exit(0 if good else 1)
    if cmd == "show" and len(sys.argv) >= 3:
        data, base = _load(sys.argv, 2)
        for i in range(COPIES):
            off = base + i * COPY_SIZE
            blk = data[off:off + COPY_SIZE].ljust(COPY_SIZE, b"\xff")
            print(f"--- copy{i} @ 0x{off:06X} ---")
            print(format_summary({f"copy{i}": parse_entries(blk, i)}))
            for row in range(0, COPY_SIZE, 16):
                chunk = blk[row:row + 16]
                hexs = " ".join(f"{b:02X}" for b in chunk)
                txt = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
                print(f"  {row:03X}  {hexs:<47}  {txt}")
        sys.exit(0)
    if cmd == "resign" and len(sys.argv) >= 5:
        inp, outp = sys.argv[2], sys.argv[3]
        idx = sys.argv[4]
        base = int(sys.argv[5], 0) if len(sys.argv) > 5 else 0
        with open(inp, "rb") as f:
            data = f.read()
        out = resign(data, idx, base)
        with open(outp, "wb") as f:
            f.write(out)
        print(f"written {outp} ({len(out)} bytes), copies={idx}, base=0x{base:x}")
        sys.exit(0)
    if cmd == "build" and len(sys.argv) >= 3:
        outp = sys.argv[2]
        flash_base = int(sys.argv[3], 0) if len(sys.argv) > 3 else MFH_FLASH_BASE
        raw = build_raw(flash_base=flash_base)
        with open(outp, "wb") as f:
            f.write(raw)
        print(f"written {outp} ({len(raw)} bytes), {len(AS202TE_DEFAULT_ENTRIES)} entries, signatures OK")
        sys.exit(0)
    print(__doc__)
    sys.exit(2)


if __name__ == "__main__":
    main()
