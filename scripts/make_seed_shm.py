#!/usr/bin/env python3
"""Creates the synthetic ADM shared-memory mocks used by the L2 simulator.

.nas.summary: 0x400-byte stand-in for the real segment; model string "AS-202TE"
is at offset 0x84 (Lookup_Nas_Info copies struct from base+0xc, Model_Supported
reads model at struct+0x78).  .nas.diskstat/.nas.partstat are zero-filled.
"""
import os
import sys

out = sys.argv[1] if len(sys.argv) > 1 else "seed/shm"
os.makedirs(out, exist_ok=True)
open(os.path.join(out, ".nas.diskstat"), "wb").write(bytes(0x400))
open(os.path.join(out, ".nas.partstat"), "wb").write(bytes(0x400))
data = bytearray(0x400)
model = b"AS-202TE\x00"
data[0x84:0x84 + len(model)] = model
open(os.path.join(out, ".nas.summary"), "wb").write(data)
print("wrote", out)
