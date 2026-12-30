#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""harness.py - fwupdate acceptance simulator.

Simulates, offline, the decision tree that the REAL /usr/sbin/fwupdate runs
before touching the flash (reverse engineered from fwupdate + libnasman):

  1. Get_Image_File_Property     -> parse header (image_type/arch/version...)
  2. Architecture_Supported      -> header 'architecture' must match NAS (x86)
  3. Model_Supported             -> header 'support_models' must contain the
                                    NAS model family (as-2xx / as-3xx)
  4. Check_Firmware_Md5sum(path) -> md5(file) == first line of <path>.md5sum
  5. Is_Same_Version / Is_Newer_Version / Is_Downgradable_To
     -> current version from /etc/nas.conf; SAME version is rejected
        ("Updating firmware to the same version is not allowed") and old
        downgrades are rejected as well.

Limitations (documented on purpose): this is a LOGICAL simulation of the
checks we could read in the disassembly, not a byte-exact re-execution of
fwupdate.  Running the real binary comes later (qemu-user).
"""
import hashlib
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fwimg import verify  # noqa: E402


def adm_version_key(v: str):
    """Order ADM versions like '3.5.9.RWM1'. Numeric triple first, then the
    build suffix.  Suffix ordering: keep a simple lexicographic fallback but
    treat a bigger numeric triple as strictly newer (that is all we need to
    make a custom image be accepted as an upgrade)."""
    m = re.match(r"(\d+)\.(\d+)\.(\d+)\.(.+)", v.strip())
    if not m:
        return (0, 0, 0, v)
    a, b, c, suf = int(m.group(1)), int(m.group(2)), int(m.group(3)), m.group(4)
    return (a, b, c, suf)


def run(img_path: str, current_version: str = "3.5.9.RWM1",
        nas_arch: str = "x86", nas_model: str = "as-2xx") -> int:
    res = verify(img_path)
    checks = res["checks"]
    fails = []

    def chk(name, cond, detail=""):
        status = "PASS" if cond else "FAIL"
        print(f"  [{status}] {name}" + (f"  ({detail})" if detail else ""))
        if not cond:
            fails.append(name)

    print(f"== harness: {img_path}")
    print(f"   current ADM on NAS: {current_version}; NAS arch={nas_arch} model={nas_model}")
    fields = res["header"]

    md5c = checks["md5_sidecar"]
    if md5c[0] == "MISSING sidecar (fwupdate requires <img>.md5sum)":
        chk("Check_Firmware_Md5sum (sidecar present)", False, md5c[0])
    else:
        chk("Check_Firmware_Md5sum", bool(md5c[0]), f"file={md5c[1]} sidecar={md5c[2]}")

    chk("Architecture_Supported", bool(checks["architecture_x86"]),
        f"header={fields.get('architecture')} nas={nas_arch}")
    chk("Model_Supported", bool(checks["model_as_2xx"]),
        f"header={fields.get('support_models')} nas={nas_model}")
    chk("image_type=firmware", bool(checks["image_type_firmware"]))
    chk("tar payload (bzImage+initramfs+builtin.tgz)", bool(checks["tar_payload"]))

    new_v = fields.get("version", "")
    cur = adm_version_key(current_version)
    nv = adm_version_key(new_v)
    same = (cur == nv)
    newer = (nv > cur)
    if same:
        chk("Is_Same_Version (must NOT be same)", False,
            "fwupdate: 'Updating firmware to the same version is not allowed'")
    else:
        chk("Is_Same_Version (must NOT be same)", True)
    chk("Is_Newer_Version", bool(newer), f"{current_version} -> {new_v}")

    print("== result:", "ACCEPTED (all checks passed)" if not fails
          else f"REJECTED: {', '.join(fails)}")
    return 0 if not fails else 1


def main() -> None:
    if len(sys.argv) < 2:
        print(__doc__)
        print("usage: harness.py <img> [current_version]")
        sys.exit(2)
    cur = sys.argv[2] if len(sys.argv) > 2 else "3.5.9.RWM1"
    sys.exit(run(sys.argv[1], cur))


if __name__ == "__main__":
    main()
