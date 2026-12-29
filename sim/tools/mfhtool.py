#!/usr/bin/env python3
"""mfhtool.py - CEFDK Master Flash Header (MFH) verifier / re-signer.

Format reverse engineered from libmfh.so (ADM 3.5.9.RWM1, i386):

  - One MFH block = 0x1e0 bytes of data + 32-byte SHA-256 digest at 0x1e0
    (sign_mfh_block_CE5300 calls sha256Verify(block, 0x1e0, digest)).
  - The MFH region keeps FOUR redundant copies of that 0x200-byte block at
    +0x000, +0x200, +0x400, +0x600 (chk_mfh_sig verifies each; writing
    re-signs all four via set_mfh_MD5_signatures).
  - MFH magic observed in convert_to_mfh: 0xDEADD00D.
  - NO RSA anywhere: the only protection is SHA-256 over the block itself,
    which means a modified block can be re-signed by us.

Usage:
  mfhtool.py verify  <dump|blocks-file>        # verify 4 copies
  mfhtool.py show    <dump|blocks-file>        # hexdump + strings of MFH area
  mfhtool.py resign  <in> <out> <index>        # re-sign copy <index> (0..3)
  mfhtool.py selftest                          # synthetic round-trip test

`<dump|blocks-file>` is either a full flash dump or a file holding the first
0x800 bytes (the 4 MFH copies) extracted from offset MFH_BASE.
This tool never touches hardware.
"""
import hashlib
import struct
import sys

BLOCK = 0x200
SIG_OFF = 0x1E0
SIG_LEN = 32
COPIES = 4
MFH_MAGIC = 0xDEADD00D


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def verify_copy(block: bytes) -> dict:
    """Verify one 0x200-byte MFH copy."""
    if len(block) < BLOCK:
        block = block + b"\xff" * (BLOCK - len(block))
    body, sig = block[:SIG_OFF], block[SIG_OFF:BLOCK]
    calc = sha256(body)
    ok = (calc == sig)
    magic = struct.unpack("<I", body[0:4])[0] if len(body) >= 4 else None
    return {
        "signature_ok": ok,
        "magic": f"0x{magic:08X}" if magic is not None else "?",
        "magic_ok": magic == MFH_MAGIC,
        "sig_stored": sig.hex(),
        "sig_calc": calc.hex(),
        "non_ff_bytes": sum(1 for b in body if b != 0xFF),
    }


def verify_all(data: bytes, base: int = 0) -> dict:
    out = {}
    for i in range(COPIES):
        blk = data[base + i * BLOCK: base + (i + 1) * BLOCK]
        out[f"copy{i}@+0x{i*BLOCK:03X}"] = verify_copy(blk)
    return out


def resign(data: bytes, index: int, base: int = 0) -> bytes:
    """Recompute SHA-256 for copy `index` and rewrite its digest field."""
    off = base + index * BLOCK
    blk = bytearray(data[off:off + BLOCK])
    if len(blk) < BLOCK:
        raise SystemExit(f"copy {index} truncated")
    blk[SIG_OFF:BLOCK] = sha256(bytes(blk[:SIG_OFF]))
    out = bytearray(data)
    out[off:off + BLOCK] = blk
    return bytes(out)


def selftest() -> bool:
    """Synthetic round-trip: build 4 valid copies, corrupt one, verify."""
    body = bytearray(BLOCK - SIG_LEN)
    struct.pack_into("<I", body, 0, MFH_MAGIC)
    for i in range(1, 0x40):
        body[i * 4] = (i * 7) & 0xFF  # fake entries
    data = bytearray(b"\xff" * (BLOCK * COPIES))
    for i in range(COPIES):
        blk = bytes(body) + sha256(bytes(body))
        data[i * BLOCK:(i + 1) * BLOCK] = blk
    res = verify_all(bytes(data))
    ok = all(v["signature_ok"] and v["magic_ok"] for v in res.values())
    if not ok:
        print("selftest FAILED at verify stage", res)
        return False
    # corrupt copy 1 body, re-sign it, verify again
    data[1 * BLOCK + 8] ^= 0xFF
    data = bytearray(resign(bytes(data), 1))
    res2 = verify_all(bytes(data))
    ok2 = all(v["signature_ok"] for v in res2.values())
    print("selftest:", "PASS" if (ok and ok2) else "FAIL")
    return bool(ok and ok2)


def show(data: bytes, base: int = 0) -> None:
    for i in range(COPIES):
        off = base + i * BLOCK
        blk = data[off:off + BLOCK]
        print(f"--- copy{i} @ +0x{off:06X}")
        for row in range(0, BLOCK, 16):
            chunk = blk[row:row + 16]
            hexs = " ".join(f"{b:02X}" for b in chunk)
            text = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
            print(f"  {row:03X}  {hexs:<47}  {text}")


def main() -> None:
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    cmd = sys.argv[1]
    if cmd == "selftest":
        sys.exit(0 if selftest() else 1)
    if cmd == "verify" and len(sys.argv) == 3:
        with open(sys.argv[2], "rb") as f:
            data = f.read()
        import pprint
        pprint.pprint(verify_all(data))
        sys.exit(0 if all(v["signature_ok"] for v in verify_all(data).values()) else 1)
    if cmd == "show" and len(sys.argv) == 3:
        with open(sys.argv[2], "rb") as f:
            data = f.read()
        show(data)
        sys.exit(0)
    if cmd == "resign" and len(sys.argv) == 5:
        with open(sys.argv[2], "rb") as f:
            data = f.read()
        out = resign(data, int(sys.argv[4]))
        with open(sys.argv[3], "wb") as f:
            f.write(out)
        print(f"written {sys.argv[3]} ({len(out)} bytes)")
        sys.exit(0)
    print(__doc__)
    sys.exit(2)


if __name__ == "__main__":
    main()
