#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""L2 test suite: real ADM 3.5.9 fwupdate (i386) under qemu-i386 with a mocked sysroot.

Runs the actual /usr/sbin/fwupdate check_fw_valid against synthetic images and
checks the exit codes.  Nothing outside sim/sysroot is touched (qemu -L . with
cwd=sysroot prefixes absolute paths).
"""
import hashlib
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.dirname(HERE)
SYSROOT = os.path.join(SIM, "sysroot")
QEMU = os.path.join(HERE, "qemu/root/usr/bin/qemu-i386")
OFFICIAL = os.path.join(os.path.dirname(SIM), "X86_3.5.9.RWM1.img")
sys.path.insert(0, HERE)
import fwimg  # noqa: E402

# exit codes observed with the real binary (function returns -err, exit = 256-err)
CODES = {
    0: "ACCEPTED",
    70: "version too old (ERR_?).-0xBA",
    71: "architecture not supported",
    74: "image invalid/damaged (header md5 mismatch)",
    75: "same version not allowed",
    76: "model not supported",
}


def make_variant(name: str, repl: dict, corrupt_payload: bool = False) -> str:
    d = bytearray(open(OFFICIAL, "rb").read())
    if repl is not None:
        for k, v in repl.items():
            key = (k + "=").encode()
            i = d.find(key)
            if i < 0:
                raise RuntimeError("missing key " + k)
            j = d.find(b"\n", i)
            d[i:j] = key + v.encode()
    digest = fwimg.compute_header_md5(bytes(d))
    i = d.find(b"md5sum=")
    d[i + 7:i + 7 + 32] = digest.encode()
    if corrupt_payload:
        d[-100] ^= 0xFF  # break md5 after sealing header
    path = os.path.join(SYSROOT, "mnt", name + ".img")
    open(path, "wb").write(d)
    return "/mnt/" + name + ".img"


def run_fwupdate(img_arg: str, cmd: str = "check_fw_valid"):
    # run the real i386 fwupdate via the isolated proot+qemu sandbox
    r = subprocess.run(
        [os.path.join(HERE, "sandbox.sh"), SYSROOT, "/usr/sbin/fwupdate", cmd, img_arg],
        cwd=SIM, capture_output=True, text=True, timeout=30)
    return r.returncode


CASES = [
    ("same_official", {}, None, 75),
    ("newer_custom", {"version": "3.6.0.RAAA"}, None, 0),
    ("older_custom", {"version": "3.5.8.RAAA"}, None, 70),
    ("wrong_model", {"version": "3.6.0.RAAA", "support_models": "as-6xx"}, None, 76),
    # fwupdate quirk: architecture is only checked when support_models is absent
    ("arch_wrong_checked", {"version": "3.6.0.RAAA", "support_models": ""}, None, 71),
    ("arch_wrong_skipped", {"version": "3.6.0.RAAA", "support_models": "as-2xx as-3xx", "architecture": "arm"}, None, 0),
    ("bad_header_md5", {}, "corrupt", 74),
]

EXTRA = [("built_from_scratch", "/mnt/built_from_scratch.img", 0)]


def main():
    os.makedirs(os.path.join(SYSROOT, "mnt"), exist_ok=True)
    # build a full custom .img from the official parts using fwimg.build
    parts = os.path.join(os.path.dirname(SIM), "extracted")
    fwimg.build(os.path.join(SYSROOT, "mnt", "built_from_scratch.img"), parts,
                {"version": "3.7.0.RAAA", "base_version": "3.5.9.RWM1"})
    failed = 0
    print(f"{'case':22s} {'expect':>6s} {'got':>4s}  result / meaning")
    for name, repl, corrupt, expect in CASES:
        p_corrupt = (corrupt == "corrupt")
        if name == "arch_wrong_checked":
            # build image with support_models line removed and architecture=arm
            d = bytearray(open(OFFICIAL, "rb").read())
            for k, v in {"version": "3.6.0.RAAA", "architecture": "arm"}.items():
                key = (k + "=").encode(); i = d.find(key); j = d.find(b"\n", i)
                d[i:j] = key + v.encode()
            i = d.find(b"support_models="); j = d.find(b"\n", i)
            del d[i:j + 1]
            dig = fwimg.compute_header_md5(bytes(d)); ii = d.find(b"md5sum=")
            d[ii + 7:ii + 7 + 32] = dig.encode()
            path = os.path.join(SYSROOT, "mnt", name + ".img")
            open(path, "wb").write(d)
            arg = "/mnt/" + name + ".img"
        else:
            arg = make_variant(name, repl, p_corrupt)
        got = run_fwupdate(arg)
        ok = (got == expect)
        failed += 0 if ok else 1
        print(f"{name:22s} {expect:6d} {got:4d}  {'PASS' if ok else 'FAIL'} ({CODES.get(got, '?')})")
    for name, arg, expect in EXTRA:
        got = run_fwupdate(arg)
        ok = (got == expect)
        failed += 0 if ok else 1
        print(f"{name:22s} {expect:6d} {got:4d}  {'PASS' if ok else 'FAIL'} ({CODES.get(got, '?')})")
    # direct test: missing support_models + wrong arch -> architecture error
    d = bytearray(open(OFFICIAL, "rb").read())
    for k, v in {"version": "3.6.0.RAAA", "architecture": "arm"}.items():
        key = (k + "=").encode(); i = d.find(key); j = d.find(b"\n", i)
        d[i:j] = key + v.encode()
    i = d.find(b"support_models="); j = d.find(b"\n", i); del d[i:j + 1]
    dig = fwimg.compute_header_md5(bytes(d)); ii = d.find(b"md5sum=")
    d[ii + 7:ii + 7 + 32] = dig.encode()
    path = os.path.join(SYSROOT, "mnt", "arch_only_bad.img"); open(path, "wb").write(d)
    got = run_fwupdate("/mnt/arch_only_bad.img")
    ok = got == 71
    print(f"{'arch_only_bad':22s} {71:6d} {got:4d}  {'PASS' if ok else 'FAIL'} ({CODES.get(got, '?')})")
    failed += 0 if ok else 1
    print("\nRESULT:", "ALL PASS" if not failed else f"{failed} FAILURES")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
