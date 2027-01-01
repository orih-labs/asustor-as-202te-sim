#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""CEFDKSIM - protocol-level simulator of the AS-202TE CEFDK recovery shell.

IMPORTANT: this is NOT the proprietary CEFDK binary. It reimplements the
shell's *command surface* (the one confirmed by docs/CEFDK-RE.md) with
faithful semantics for what the rehearsal needs:

  - `tftp get <ip> <buf> <file>`   (served from a local directory)
  - `md5 <src> <size>`             (RAM hash)
  - `spi_flash rd|wr <addr> <buffer> <size>`
  - `mfh list` parsed from the actual flash image (via sim/tools/mfhtool)
  - `ip set/info`, `ord/ord2/ord4`, `dump`, `script`, `bootflash`,
    `bootkernel`, `help`, `exit`

SPI write policy (--wr-policy):
  warn  (default) raw NOR program semantics: programming can only clear
        bits (AND), so writing over a non-erased area silently corrupts it
        and the simulator warns. This mirrors hardware reality.
  erase  the write erases the target range first (what a recovery "write"
        command most plausibly does internally; the real behavior is
        unknown from static RE - the runbook's read-back + md5 is what
        proves a write either way).

Purpose: rehearse the recovery runbook end-to-end offline - including a
full restore drill - before touching the real board.
"""
import argparse
import hashlib
import os
import sys

FLASH_SIZE = 0x1000000
RAM_SIZE = 0x4000000          # 64 MiB addressable window
DEFAULT_RAM_BASE = 0x02000000

BANNER = ("WARM_BOOT Intel(R) Consumer Electronics Firmware Development Kit "
          "(Intel(R) CEFDK) [SIMULATED]\n"
          "CEFDK Version : CE5300 (SIMULATED - protocol-level, see sim/cefdksim/)")


class Flash:
    """16 MiB SPI NOR with real programming semantics (AND-only)."""

    def __init__(self, path):
        with open(path, "rb") as f:
            self.data = bytearray(f.read(FLASH_SIZE))
        if len(self.data) < FLASH_SIZE:
            self.data += b"\xff" * (FLASH_SIZE - len(self.data))

    def read(self, addr, size):
        self._check(addr, size)
        return bytes(self.data[addr:addr + size])

    def program(self, addr, data):
        """NOR program: can only clear bits (dst = dst AND src)."""
        self._check(addr, len(data))
        dst = self.data[addr:addr + len(data)]
        needs_erase = sum(1 for a, b in zip(dst, data) if b & ~a)
        self.data[addr:addr + len(data)] = bytes(a & b for a, b in zip(dst, data))
        return needs_erase

    def erase(self, addr, size):
        self._check(addr, size)
        self.data[addr:addr + size] = b"\xff" * size

    @staticmethod
    def _check(addr, size):
        if addr < 0 or size < 0 or addr + size > FLASH_SIZE:
            raise ValueError(f"flash range 0x{addr:x}+0x{size:x} out of bounds")


class Shell:
    def __init__(self, flash_path, tftp_dir, wr_policy="warn",
                 ram_base=DEFAULT_RAM_BASE, infile=sys.stdin, outfile=sys.stdout):
        self.flash_path = flash_path
        self.flash = Flash(flash_path)
        self.tftp_dir = tftp_dir
        self.wr_policy = wr_policy
        self.ram = bytearray(RAM_SIZE)
        self.ram_base = ram_base          # ram[i] == address ram_base + i
        self.ip = None
        self.script_on = True
        self._in = infile
        self._out = outfile

    def out(self, text=""):
        print(text, file=self._out)

    def _ram_ptr(self, addr, size):
        if self.ram_base <= addr < self.ram_base + RAM_SIZE:
            off = addr - self.ram_base
            if off + size > RAM_SIZE:
                raise ValueError(f"RAM range 0x{addr:x}+0x{size:x} out of window")
            return "ram", off
        if 0 <= addr < FLASH_SIZE:
            return "flash", addr
        raise ValueError(f"address 0x{addr:x} not in RAM window nor flash")

    def _mem_read(self, addr, size):
        kind, off = self._ram_ptr(addr, size)
        if kind == "ram":
            return bytes(self.ram[off:off + size])
        return self.flash.read(addr, size)

    def _mem_write(self, addr, data):
        kind, off = self._ram_ptr(addr, len(data))
        if kind == "flash":
            return self.flash.program(addr, data)  # NOR program semantics
        self.ram[off:off + len(data)] = data
        return 0

    @staticmethod
    def parse_num(text):
        return int(text, 0)

    # ---------- commands ----------
    def cmd_help(self, args):
        self.out("cefdk (SIMULATED) commands:")
        self.out("  ip set <ip> <mask> <gw> | ip info")
        self.out("  tftp get <server ip> <buffer addr> <file>")
        self.out("  md5 <src> <size>")
        self.out("  spi_flash rd|wr <flash addr> <RAM buffer> <size>")
        self.out("  ord <addr> | ord2 <addr> [val] | ord4 <addr> [val]")
        self.out("  dump <addr> <size>")
        self.out("  mfh list")
        self.out("  script on|off|info")
        self.out("  bootflash | bootkernel   (no-op in the simulator)")
        self.out("  exit")

    def cmd_ip(self, args):
        if args[:1] == ["set"]:
            if len(args) != 4:
                self.out("usage: ip set <static IP address> <subnet mask> <gateway address>")
                return 1
            self.ip = args[1]
            self.out(f"IP address      : {self.ip}")
            self.out(f"Subnet mask     : {args[2]}")
            self.out(f"Gateway address : {args[3]}")
            return 0
        self.out(f"IP address      : {self.ip or '(unset)'}")
        self.out("MAC address is    : 00:00:00:00:00:00 [SIMULATED]")
        return 0

    def cmd_tftp(self, args):
        if args[:1] != ["get"] or len(args) != 4:
            self.out("usage: tftp get <dest ip address> <buffer address> <file name>")
            return 1
        _, _server, buf_s, fname = args
        path = os.path.join(self.tftp_dir, os.path.basename(fname))
        if not os.path.isfile(path):
            self.out(f"TFTP error: file not found on server: {fname}")
            return 1
        buf = self.parse_num(buf_s)
        with open(path, "rb") as f:
            data = f.read()
        self._mem_write(buf, data)
        self.out(f"TFTP get {fname}: {len(data)} bytes -> 0x{buf:x} [ok]")
        return 0

    def cmd_md5(self, args):
        if len(args) != 2:
            self.out("usage: md5 <src> <size>")
            return 1
        src, size = self.parse_num(args[0]), self.parse_num(args[1])
        data = self._mem_read(src, size)
        self.out(f"MD5 = {hashlib.md5(data).hexdigest()}")
        return 0

    def cmd_spi_flash(self, args):
        if not args or args[0] == "info":
            self.out("Coming soon! Please be patient. :-)")
            return 0
        if args[0] not in ("rd", "wr") or len(args) != 4:
            self.out("spi_flash <rd|wr> <addr> <buffer> <size>")
            return 1
        op = args[0]
        flash_addr = self.parse_num(args[1])
        buf = self.parse_num(args[2])
        size = self.parse_num(args[3])
        try:
            if op == "rd":
                data = self.flash.read(flash_addr, size)
                self._mem_write(buf, data)          # plain copy into RAM
                self.out(f"Read 0x{size:x} bytes from address 0x{flash_addr:x} "
                         f"to buffer 0x{buf:x} successfully")
            else:
                data = self._mem_read(buf, size)
                if self.wr_policy == "erase":
                    self.flash.erase(flash_addr, size)
                    self.flash.program(flash_addr, data)
                    note = "[erased then programmed; verify with read-back + md5]"
                else:
                    needs = self.flash.program(flash_addr, data)
                    note = ("[NOR program: AND semantics] WARNING: target was not "
                            "erased - bits that needed 0->1 were lost"
                            if needs else "[NOR program: AND semantics, clean]")
                self.out(f"Write 0x{size:x} bytes to address 0x{flash_addr:x} "
                         f"from buffer 0x{buf:x} done {note}")
        except ValueError as e:
            self.out(f"spi_flash: {e}")
            return 1
        return 0

    def cmd_ord(self, args):
        addr = self.parse_num(args[0])
        data = self._mem_read(addr, 1)
        self.out(f"0x{addr:x}: 0x{data[0]:02x}")
        return 0

    def _ordn(self, args, width):
        addr = self.parse_num(args[0])
        if len(args) > 1:
            val = self.parse_num(args[1]) & ((1 << (width * 8)) - 1)
            self._mem_write(addr, val.to_bytes(width, "little"))
            self.out(f"0x{addr:x} <= 0x{val:0{width * 2}x}")
            return 0
        data = self._mem_read(addr, width)
        self.out(f"0x{addr:x}: 0x{int.from_bytes(data, 'little'):0{width * 2}x}")
        return 0

    def cmd_dump(self, args):
        if len(args) < 2:
            self.out("usage: dump <addr> <size>")
            return 1
        addr, size = self.parse_num(args[0]), self.parse_num(args[1])
        size = min(size, 4096)
        data = self._mem_read(addr, size)
        for i in range(0, len(data), 16):
            row = data[i:i + 16]
            hexs = " ".join(f"{b:02X}" for b in row)
            asc = "".join(chr(b) if 32 <= b < 127 else "." for b in row)
            self.out(f"{addr + i:08X}  {hexs:<47}  {asc}")
        return 0

    def cmd_mfh(self, args):
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                        "..", "tools"))
        import mfhtool  # noqa: PLC0415
        sub = args[0] if args else "list"
        if sub not in ("list", "info"):
            self.out(f"mfh {sub}: not supported in the simulator (read-only)")
            return 1
        shown = False
        for i in range(4):
            blk = bytes(self.flash.data[0x80000 + i * 0x200:0x80000 + (i + 1) * 0x200])
            res = mfhtool.parse_entries(blk, i)
            if not res.get("present"):
                continue
            shown = True
            self.out(f"--- copy{i} (entries={len(res['entries'])}) ---")
            for e in res["entries"]:
                self.out(f"  type=0x{e['type']:08x} ({e['type_name']:11s}) "
                         f"off=0x{e['offset']:06x} size=0x{e['size']:06x} "
                         f"active={e['active']}")
        if not shown:
            self.out("MFH: no valid copy found")
        return 0

    def cmd_script(self, args):
        sub = args[0] if args else "info"
        if sub == "on":
            self.script_on = True
        elif sub == "off":
            self.script_on = False
        self.out(f"automatic boot script: {'on' if self.script_on else 'off'} [SIMULATED]")
        return 0

    def cmd_bootflash(self, args):
        self.out("bootflash: would boot RedBoot from flash [SIMULATED no-op]")
        return 0

    def cmd_bootkernel(self, args):
        self.out('bootkernel: would boot the kernel (see "mfh list") [SIMULATED no-op]')
        return 0

    HANDLERS = {
        "help": "cmd_help", "ip": "cmd_ip", "tftp": "cmd_tftp", "md5": "cmd_md5",
        "spi_flash": "cmd_spi_flash", "ord": "cmd_ord",
        "dump": "cmd_dump", "mfh": "cmd_mfh", "script": "cmd_script",
        "bootflash": "cmd_bootflash", "bootkernel": "cmd_bootkernel",
    }

    def run_one(self, line):
        line = line.strip()
        if not line or line.startswith("#"):
            return 0
        parts = line.split()
        cmd, args = parts[0], parts[1:]
        if cmd in ("exit", "quit"):
            return -1
        if cmd in ("ord2", "ord4"):
            return self._ordn(args, 2 if cmd == "ord2" else 4)
        handler = self.HANDLERS.get(cmd)
        if handler is None:
            self.out(f"Unknown command: {cmd} (try help)")
            return 1
        return getattr(self, handler)(args)

    def repl(self):
        try:
            for line in self._in:
                if self.run_one(line) == -1:
                    break
        finally:
            # persist flash modifications (the rehearsal is read-only, the
            # restore drill writes - both must be reflected in the file)
            with open(self.flash_path, "wb") as f:
                f.write(self.flash.data)
        return 0


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--flash", required=True,
                    help="16 MiB flash image (use a COPY - writes land here)")
    ap.add_argument("--tftp-dir", default=".",
                    help="directory acting as the TFTP server root")
    ap.add_argument("--wr-policy", choices=("warn", "erase"), default="warn")
    ap.add_argument("--ram-base", type=lambda x: int(x, 0), default=DEFAULT_RAM_BASE)
    ap.add_argument("--banner", action="store_true")
    args = ap.parse_args()

    shell = Shell(args.flash, args.tftp_dir, args.wr_policy, args.ram_base)
    if args.banner:
        shell.out(BANNER)
    sys.exit(shell.repl())


if __name__ == "__main__":
    main()
