#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""tftp_server.py - minimal read-only TFTP server (RFC 1350) for CEFDK recovery.

Serves files from a directory over TFTP so the AS-202TE CEFDK shell can load
a verified flash backup into RAM before restoring it:

    python3 scripts/tftp_server.py <serve_dir> [port]      # default port 69

CEFDK side (from docs/RECOVERY-RUNBOOK.md):
    ip set <nas ip> <mask> <gw>
    tftp get <this server's IP> 0x02000000 mtd0.bin
    md5 0x02000000 0x01000000

Read-only: GET (RRQ) only; PUT/WRQ is refused. Stop-and-wait with retransmit.
"""
import os
import socket
import struct
import sys
import threading
import time

DEFAULT_PORT = 69
BLOCK = 512
TIMEOUT = 2.0
TRIES = 5
OP_RRQ, OP_WRQ, OP_DATA, OP_ACK, OP_ERR = 1, 2, 3, 4, 5


def err(code: int, msg: bytes) -> bytes:
    return struct.pack(">HH", OP_ERR, code) + msg + b"\0"


def send_file(sock: socket.socket, addr, path: str) -> None:
    data = open(path, "rb").read()
    nblocks = (len(data) + BLOCK - 1) // BLOCK
    block = 1
    while block <= nblocks:
        payload = data[(block - 1) * BLOCK: block * BLOCK]
        pkt = struct.pack(">HH", OP_DATA, block & 0xFFFF) + payload
        for _ in range(TRIES):
            sock.sendto(pkt, addr)
            sock.settimeout(TIMEOUT)
            try:
                resp, _ = sock.recvfrom(516)
            except socket.timeout:
                continue
            if len(resp) >= 4 and struct.unpack(">H", resp[:2])[0] == OP_ACK:
                if struct.unpack(">H", resp[2:4])[0] == (block & 0xFFFF):
                    break
            if len(resp) >= 4 and struct.unpack(">H", resp[:2])[0] == OP_ERR:
                return
        else:
            print(f"tftp: no ACK for block {block}, aborting")
            return
        block += 1
    # final zero-length block terminator for multiples of 512
    if nblocks and len(data) % BLOCK == 0:
        pkt = struct.pack(">HH", OP_DATA, (nblocks + 1) & 0xFFFF)
        for _ in range(TRIES):
            sock.sendto(pkt, addr)
            sock.settimeout(TIMEOUT)
            try:
                resp, _ = sock.recvfrom(516)
                if len(resp) >= 4 and struct.unpack(">H", resp[:2])[0] == OP_ACK:
                    break
            except socket.timeout:
                continue
        else:
            print("tftp: no final ACK (file likely transferred fine)")


def handle(sock: socket.socket, serve_dir: str, data: bytes, addr) -> None:
    if len(data) < 4:
        return
    opcode = struct.unpack(">H", data[:2])[0]
    parts = data[2:].split(b"\0")
    if opcode == OP_WRQ:
        sock.sendto(err(4, b"read-only server"), addr)
        print(f"tftp: refused WRQ from {addr}")
        return
    if opcode != OP_RRQ:
        return
    name = parts[0].decode("latin1", "replace")
    name = os.path.basename(name)  # no path traversal
    path = os.path.join(serve_dir, name)
    if not os.path.isfile(path):
        print(f"tftp: not found: {name}")
        sock.sendto(err(1, b"file not found"), addr)
        return
    print(f"tftp: sending {name} ({os.path.getsize(path)} bytes) to {addr}")
    # per-transfer socket (RFC 1350): the client ACKs to the source port of
    # the DATA packets; sharing the listening socket would race with the
    # main loop for those ACKs.
    xfer = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        send_file(xfer, addr, path)
    finally:
        xfer.close()


def main() -> None:
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    serve_dir = sys.argv[1]
    port = int(sys.argv[2]) if len(sys.argv) > 2 else DEFAULT_PORT
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", port))
    print(f"TFTP read-only server: dir={serve_dir} port={port} (Ctrl+C to stop)")
    while True:
        try:
            data, addr = sock.recvfrom(1024)
        except KeyboardInterrupt:
            break
        threading.Thread(target=handle, args=(sock, serve_dir, data, addr),
                         daemon=True).start()
        time.sleep(0)  # yield


if __name__ == "__main__":
    main()
