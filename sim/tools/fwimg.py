#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""fwimg.py - parse, verify and BUILD Asustor ADM firmware .img files.

Format reverse-engineered from X86_3.5.9.RWM1.img + fwupdate/libnasman disassembly:

  - The file is a POSIX shell script header (exactly `kernel_skip` lines, 21 for
    the X86 image) followed by a tar archive containing:
        initramfs initramfs.cksum initramfs.md5sum
        builtin.tgz builtin.tgz.cksum builtin.tgz.md5sum
        bzImage bzImage.cksum bzImage.md5sum
  - Header keys used by fwupdate: image_type, architecture, support_models,
    version, base_version, kernel_skip, initramfs_size, initramfs_skip,
    builtinfs_size, builtinfs_skip, body_skip, script_line, md5sum.
  - libnasman Check_Firmware_Md5sum(path) = md5(whole file) compared with the
    FIRST LINE of a sidecar file "<path>.md5sum" (Get_Md5file_Md5sum opens
    "<path>.md5sum" and fgets it). The header `md5sum=` field is metadata, the
    REAL acceptance check is the sidecar.

This tool NEVER writes to a device; it is part of the pre-flash simulator.
"""
import hashlib
import io
import os
import re
import subprocess
import sys
import tarfile

EXPECTED_HEADER_LINES = 20  # header lines; kernel_skip/tail -n +21 means 20 lines skipped


KNOWN_KEYS = (
    "image_type", "architecture", "support_models", "version", "base_version",
    "kernel_skip", "initramfs_size", "initramfs_skip", "builtinfs_size",
    "builtinfs_skip", "body_skip", "script_line", "md5sum",
)


def parse_header(data: bytes) -> dict:
    """Parse the key=value shell header of an .img (first 4 KB only, known keys)."""
    fields = {}
    head = data[:4096]
    for m in re.finditer(rb"^([a-zA-Z_][a-zA-Z0-9_]*)=([^\r\n]*)", head, re.M):
        k = m.group(1).decode("ascii", "replace")
        if k not in KNOWN_KEYS:
            continue
        v = m.group(2).decode("ascii", "replace").strip()
        fields.setdefault(k, v)
    return fields


def md5_file(path: str) -> str:
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 16), b""):
            h.update(chunk)
    return h.hexdigest()


def _md5_filler() -> str:
    """Field replacement used by fwupdate's embedded MD5 check (0x8050ea0).

    Disassembly shows the 16-byte string "ASUSTOR" + 9 NULs is MD5'd and the
    resulting 32-char lowercase hex string is written over the 32 bytes that
    follow "md5sum=" before hashing the whole file.
    """
    return hashlib.md5(b"ASUSTOR" + b"\x00" * 9).hexdigest()


def compute_header_md5(data: bytes):
    """MD5 of the file with the md5sum value replaced by md5hex(ASUSTOR\0*9)."""
    i = data.find(b"md5sum=")
    if i < 0:
        return None
    d = bytearray(data)
    d[i + 7:i + 7 + 32] = _md5_filler().encode()
    return hashlib.md5(bytes(d)).hexdigest()


def extract(img_path: str, outdir: str) -> dict:
    """Extract the tar payload starting after the header lines."""
    with open(img_path, "rb") as f:
        data = f.read()
    fields = parse_header(data)
    # kernel_skip=21 means `tail -n +21`: skip 20 lines
    skip_lines = int(fields.get("kernel_skip", EXPECTED_HEADER_LINES + 1)) - 1
    off = 0
    for _ in range(skip_lines):
        off = data.index(b"\n", off) + 1
    tar_data = data[off:]
    os.makedirs(outdir, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(tar_data), mode="r:") as tf:
        tf.extractall(outdir)
    return fields


def _cksum_table():
    table = []
    for i in range(256):
        c = i << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if (c & 0x80000000) else (c << 1) & 0xFFFFFFFF
        table.append(c)
    return table


_CKSUM_TABLE = _cksum_table()


def posix_cksum(data: bytes):
    """POSIX `cksum` CRC (name+length), used by ASUSTOR .cksum and bootprop.

    Note: this is NOT zlib.crc32().  The ADM bootprop stores this value in
    Mfh_Write_SysParam and RedBoot's POSIX cksum check compares it against the
    real kernel/initramfs bytes.
    """
    crc = 0
    tbl = _CKSUM_TABLE
    for b in data:
        crc = ((crc << 8) & 0xFFFFFFFF) ^ tbl[((crc >> 24) ^ b) & 0xFF]
    n = len(data)
    while n:
        crc = ((crc << 8) & 0xFFFFFFFF) ^ tbl[((crc >> 24) ^ (n & 0xFF)) & 0xFF]
        n >>= 8
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF, len(data)


def _write_sidecars(stage: str, names) -> None:
    """Create <name>.md5sum / <name>.cksum in the official format if missing."""
    for name in names:
        p = os.path.join(stage, name)
        if not os.path.exists(p):
            continue
        md5p = p + ".md5sum"
        if not os.path.exists(md5p):
            digest = md5_file(p)
            with open(md5p, "w") as f:
                f.write(f"{digest}  /asustor/custom/{name}\n")
        cksump = p + ".cksum"
        if not os.path.exists(cksump):
            data = open(p, "rb").read()
            crc, size = posix_cksum(data)
            with open(cksump, "w") as f:
                f.write(f"{crc} {size} /asustor/custom/{name}\n")


def build(out_img: str, parts_dir: str, header: dict) -> None:
    """Build a custom .img in the official layout.

    parts_dir must contain bzImage, initramfs, builtin.tgz (sidecars are
    generated automatically if absent).  The header is rendered with EXACTLY
    20 lines (kernel_skip=21 -> tail -n +21 skips the 20 header lines).
    The embedded md5sum is computed with the official ASUSTOR filler rule.
    """
    import shutil
    import tempfile

    keys = ["image_type", "architecture", "support_models", "version",
            "kernel_skip", "initramfs_size", "initramfs_skip",
            "builtinfs_size", "builtinfs_skip", "body_skip", "script_line",
            "md5sum", "base_version"]
    hdr = {
        "image_type": "firmware",
        "architecture": "x86",
        "support_models": "as-2xx as-3xx",
        "kernel_skip": "21",
        "body_skip": "21",
        # constants from the official 3.5.9 image (not yet decoded)
        "initramfs_skip": "525776",
        "builtinfs_skip": "525776",
        "script_line": "525776",
    }
    hdr.update(header)
    stage = tempfile.mkdtemp(prefix="fwbuild_")
    try:
        for name in ("initramfs", "builtin.tgz", "bzImage"):
            src = os.path.join(parts_dir, name)
            if not os.path.exists(src):
                raise SystemExit(f"missing part: {name}")
            shutil.copyfile(src, os.path.join(stage, name))
            for ext in (".md5sum", ".cksum"):
                sp = os.path.join(parts_dir, name + ext)
                if os.path.exists(sp):
                    shutil.copyfile(sp, os.path.join(stage, name + ext))
        _write_sidecars(stage, ("initramfs", "builtin.tgz", "bzImage"))
        hdr.setdefault("initramfs_size", str(os.path.getsize(os.path.join(stage, "initramfs"))))
        hdr.setdefault("builtinfs_size", str(os.path.getsize(os.path.join(stage, "builtin.tgz"))))
        hdr.setdefault("version", "3.5.9.RWM1")
        hdr.setdefault("base_version", "3.5.9.RWM1")
        hdr.setdefault("md5sum", "0" * 32)

        lines = ["#!/bin/sh", ""]
        for k in keys:
            if k in hdr and str(hdr[k]) != "":
                lines.append(f"{k}={hdr[k]}")
        lines += ["", 'echo ""', 'echo "$0 [options]"', 'echo ""', "exit 0;"]
        while len(lines) < EXPECTED_HEADER_LINES:
            lines.append("")
        if len(lines) != EXPECTED_HEADER_LINES:
            raise SystemExit(f"header must be exactly {EXPECTED_HEADER_LINES} lines, got {len(lines)}")

        order = ["initramfs", "initramfs.cksum", "initramfs.md5sum",
                 "builtin.tgz", "builtin.tgz.cksum", "builtin.tgz.md5sum",
                 "bzImage", "bzImage.cksum", "bzImage.md5sum"]
        with open(out_img, "wb") as out:
            out.write(("\n".join(lines) + "\n").encode())
            with tarfile.open(fileobj=out, mode="w") as tf:
                for name in order:
                    p = os.path.join(stage, name)
                    if os.path.exists(p):
                        tf.add(p, arcname=name)
        data = bytearray(open(out_img, "rb").read())
        digest = compute_header_md5(bytes(data))
        i = data.find(b"md5sum=")
        data[i + 7:i + 7 + 32] = digest.encode()
        with open(out_img, "wb") as f:
            f.write(data)
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def make_sidecar(img_path: str) -> str:
    """Create the <img>.md5sum sidecar that fwupdate's MD5 check reads."""
    digest = md5_file(img_path)
    sidecar = img_path + ".md5sum"
    with open(sidecar, "w") as f:
        f.write(digest + "\n")
    return sidecar


def verify(img_path: str) -> dict:
    """Replicates the acceptance checks we have reverse engineered so far."""
    r = {"img": img_path, "checks": {}}
    with open(img_path, "rb") as f:
        data = f.read()
    fields = parse_header(data)
    r["header"] = fields

    r["checks"]["file_exists"] = os.path.exists(img_path)

    stored_md5 = fields.get("md5sum", "")
    calc_md5 = compute_header_md5(data)
    r["checks"]["header_md5"] = (stored_md5.lower() == calc_md5, stored_md5, calc_md5)

    # NOTE: the .img itself is validated by the embedded header md5sum (above),
    # not by a sidecar.  Sidecars <file>.md5sum in the tar are used by
    # Check_Firmware_Md5sum for bzImage/initramfs/builtin.tgz after extraction.
    sidecar = img_path + ".md5sum"
    if os.path.exists(sidecar):
        want = open(sidecar).read().strip().split()[0].lower()
        got = hashlib.md5(data).hexdigest()
        r["checks"]["img_sidecar_optional"] = (got == want, got, want)
    else:
        r["checks"]["img_sidecar_optional"] = "absent (not required by check_fw_valid)"

    r["checks"]["architecture_x86"] = fields.get("architecture") == "x86"
    models = fields.get("support_models", "")
    r["checks"]["model_as_2xx"] = ("as-2xx" in models.lower())
    r["checks"]["image_type_firmware"] = fields.get("image_type") == "firmware"

    skip_lines = int(fields.get("kernel_skip", EXPECTED_HEADER_LINES + 1)) - 1
    ok_tar = False
    try:
        off = 0
        for _ in range(skip_lines):
            off = data.index(b"\n", off) + 1
        with tarfile.open(fileobj=io.BytesIO(data[off:]), mode="r:") as tf:
            names = tf.getnames()
            ok_tar = {"bzImage", "initramfs", "builtin.tgz"} <= set(names)
            r["tar_members"] = names
    except Exception as e:  # noqa: BLE001
        r["tar_error"] = str(e)
    r["checks"]["tar_payload"] = ok_tar
    return r


def main() -> None:
    if len(sys.argv) < 3:
        print(__doc__)
        print("usage: fwimg.py verify <img> | extract <img> <dir> | "
              "build <out.img> <parts_dir> 'key=val,key=val' | sidecar <img>")
        sys.exit(2)
    cmd = sys.argv[1]
    if cmd == "verify":
        r = verify(sys.argv[2])
        import pprint
        pprint.pprint(r)
    elif cmd == "extract":
        f = extract(sys.argv[2], sys.argv[3])
        print(f)
    elif cmd == "sidecar":
        print(make_sidecar(sys.argv[2]))
    elif cmd == "build":
        header = {}
        if len(sys.argv) > 4 and sys.argv[4].strip():
            for kv in sys.argv[4].split(","):
                k, v = kv.split("=", 1)
                header[k] = v
        build(sys.argv[2], sys.argv[3], header)
    else:
        sys.exit(2)


if __name__ == "__main__":
    main()
