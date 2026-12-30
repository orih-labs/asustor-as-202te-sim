#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Creates the synthetic /dev/shm mocks used by the L2 simulator.

All files are tiny synthetic stand-ins (no vendor data):
  .nas.summary   : 0x3a18 bytes (14872; size from rgsilva.com part 2 /
                   Create_Nas_Summary). Lookup_Nas_Info copies _T_NAS_PROP_
                   from base+0x0c; Model_Supported reads model at struct+0x78
                   (file 0x84). struct+0x04 (file 0x10) is the SATA port count
                   (2 for AS-202TE).
  .nas.diskstat  : 0xee0 bytes (3808), zeroed
  .nas.partstat  : 0xff0 bytes (4080), zeroed
  HALINFO        : 0xdc zero bytes (libnhal Hal_Lookup_Hardware_Info mmaps 220 B;
                   must be writable, mode 0666)
  sem.*          : 16-byte glibc i386 sem_t templates with initial value 1
                   (first 8 bytes 02 00 00 00 80 00 00 00, rest zero), mode 0666.
                   Needed because sem_open() creates files with mode 01130 which
                   non-root host uid cannot reopen (root on the real NAS bypasses
                   this; the sandbox uses proot -0 to fake root as well).
"""
import os
import stat
import sys

out = sys.argv[1] if len(sys.argv) > 1 else "seed/shm"
os.makedirs(out, exist_ok=True)

open(os.path.join(out, ".nas.diskstat"), "wb").write(bytes(0xEE0))
open(os.path.join(out, ".nas.partstat"), "wb").write(bytes(0xFF0))
data = bytearray(0x3A18)
# minimal _T_NAS_PROP_ header bytes (base+0x0c): version-like flags + SATA count
data[0x0C:0x14] = bytes([0x01, 0x00, 0x03, 0x03, 0x02, 0x00, 0x03, 0x26])
model = b"AS-202TE\x00"
data[0x84:0x84 + len(model)] = model
open(os.path.join(out, ".nas.summary"), "wb").write(data)
open(os.path.join(out, "HALINFO"), "wb").write(bytes(0xdc))
os.chmod(os.path.join(out, "HALINFO"), 0o666)

sem = bytes.fromhex("0200000080000000") + bytes(8)
for name in ("sem.fwupdate_read_try", "sem.fwupdate_shm",
             "sem.fwupdate_reader_queue", "sem.AS_FW_UPDATE",
             "sem.HALINFO_SEMAPHORE"):
    p = os.path.join(out, name)
    open(p, "wb").write(sem)
    os.chmod(p, 0o666)
print("wrote", out)
