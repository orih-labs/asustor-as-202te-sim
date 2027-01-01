# CEFDK targeted reverse engineering (2027-01-01)

Static RE of the CEFDK shell binary inside the verified factory dump
(`local-runs/mtd0.bin`, region `0x0..0x80000`), focused on the `spi_flash`
command — the command a flash restore would use. Tools: `objdump -D -b
binary -m i386` over extracted slices; all offsets below are dump offsets.

## Image structure

The first 512 KiB of flash contains **two near-identical, separately
linked copies** of the CEFDK shell:

| Copy | Flash range | Notes |
|---|---|---|
| copy A (`cefdk_s2` MFH territory) | `0x10000..0x7f000` | strings/usage at `0x60000..0x78000`; command table at `0x6a150`; `spi_flash` handler at `0x53eef` |
| copy B (`bl_params` region) | `0xb15f0..0x1315f0` | same code; `spi_flash` handler at `0xc539e`; also contains RedBoot (`version 1.0023`) and the boot banners (`Hit a key to start the shell...` at `0xd8be3`) |

Handler prologues are byte-identical except 8 pointer-immediate bytes
(each copy has its own link base). Copy A references strings as
`0x7c0000 + dump_offset`; copy B references its own strings with a
different base (e.g. its `spi_flash` string at `0xdc195` is pushed as
`0x82aba5`, base `0x74ea10`).

**The stored copies are not a flat image of RAM**: relative calls from the
handlers land in `0xf4`-filled zones in *both* copies. Stage-1 prints
`VERIFY_S2: PASS/FAIL` and loads `STAGE2_CODE`/`STAGE2_AUTH` via MFH
entries — i.e. the runtime image is materialized by stage-1, so the
low-level `spi_flash` transfer functions are not recoverable as flat
bytes from the stored image alone.

## MFH at `0x80000` (validated by CEFDK and cross-checked with openHC)

The CEFDK boot path consumes the Master Flash Header at flash `0x80000`:
**4 copies of 0x200 bytes** (at `+0x000/+0x200/+0x400/+0x600`), each with a
header (`present=1`, next-copy flash pointer, entry count, boot-list count),
32-byte entries, and a **SHA-256 at +0x1e0 over bytes `[0..0x1e0)`**.
Entry layout: `type@+0x00`, `id@+0x04`, `flags@+0x08` (active =
`0x80000000`), `flash_offset@+0x0c`, `size@+0x10`, 12-byte label at
`+0x14`. Types relevant to boot: `0x07` kernel, `0x0b` ramdisk, `0x15`
script (`0x15` is the autoscript entry, not a "kernel real type").

openHC (same CE5300 SoC) independently confirmed the layout against live
Control4 tables and reproduced CEFDK `mfh add script` byte-for-byte; their
"last item type=0" observation is an artifact of framing entries 8 bytes
late (see `docs/L2.md`, "Cross-check against openHC live CE5300 tables").
Because CEFDK checks the SHA-256 before the serial console appears, editing
any MFH copy without re-signing it can hang the board before the shell or
recovery prompt. Our tooling (`sim/tools/mfhtool.py`) parses, builds,
re-signs, appends/removes script entries, and verifies all four copies;
`board_sim.py` checks all copies after update and rollback.

## Runtime segment layout (inferred from call-target arithmetic)

Resolving every `call rel32` in both handlers as a *file* offset shows a
consistent split:

- `parseNum` and the usage printer resolve **inside each copy's own file
  area** (copy A: `0x5fa8f`, `0x53ea5`; copy B: `0xd0cc5`, `0xc5354`);
- the libc-style helpers (`strcmp`/`puts`) and the low-level SPI flash
  transfer functions resolve to **negative file offsets** — i.e. to VMAs
  *outside* the stored region, at `~0xE7xxx..0xEB1xx` for copy A (shell
  linked at `0x7d0000`, helpers ~0x68000 above its end) and correspondingly
  below copy B's base.

## Runtime image reconstruction (SOLVED)

The S1 loader (vma base **0xF0000**) has a segment load table at vma
**0xFC88C** (file offset 0xC88C) of 16-byte records
`{tag, dst_vma, src_flash, size}`, terminated by all-zero. The loader loop
at vma 0xF00A0 copies each `src_flash..src+size` to `dst_vma`:

| tag | dst_vma | src_flash | size | what (verified) |
|---|---|---|---|---|
| 5 | `0x0C0000` | `0x010000` | `0x30000` | helpers/libc: `strcmp`/`puts`/SPI transfer helpers (`0xE8517..0xEB139` calls resolve here) |
| 6 | `0x800000` | `0x040000` | `0x3F000` | shell: commands table + `spi_flash` handler (`0x813EEF`) + strings (`0x82B2C1` = "spi_flash") |
| 0 | — | — | — | terminator |

S1 itself lives at vma `0xF0000` (file 0..0x10000; strings referenced as
`0xFC68B` etc. confirm the base). `scripts/cefdk_runtime.py` reconstructs
the runtime image from the dump and validates the mapping (all five
checks OK, capture in docs). Earlier "runtime not in the flash" statement
is corrected: the runtime image IS reconstructible offline from the
verified dump using the S1 load table.

## `spi_flash` command interface (confirmed from code, both copies)

Handler parses exactly 5 arguments:

```
spi_flash rd <addr> <buffer> <size>
spi_flash wr <addr> <buffer> <size>
spi_flash info                -> "Coming soon! Please be patient. :-)"  (stub)
```

- `addr`: parsed with a `parseNum` helper, error string
  `parseNum(argv[2], &addr, "SPI NOR addr in bytes") failed`
- `buffer`: `parseNum(argv[3], &buffer, "memory buffer pointer") failed`
- `size`: `parseNum(argv[4], &size, "size to read in bytes"|"size to
  write in bytes") failed`
- unknown subcommand -> usage printer (prints the `spi_flash <rd|wr>`
  usage block, dump `0x6b26f`).

This confirms the runbook's argument order
(`spi_flash <rd|wr> <flash addr> <RAM buffer> <size>`, usage at `0x6b26f`).

## Command table (copy A, at `0x6a150`)

Entries are `{name_ptr, help_ptr, handler_ptr, 0}` (16 bytes). Confirmed
handlers include `bootflash` (`0x8114d0`), `bootkernel` (`0x811a17`),
`md5` (`0x8121e2`), `sha` (`0x81233d`), `emmc` (`0x8125a6`), `spi_flash`
(`0x813eef`), `expflash`, i2c, pci tools.

## Additional read-only commands present (relevant to the rehearsal)

Both copies contain a RedBoot-style toolset beyond the CEFDK commands:

- `ord` / `ord2` / `ord4` — "Read or write to memory" (byte/word/dword):
  `ord[2|4].Read or write to memory.` (dump `0x76159`, `0xe6fd3`)
- `dump` — "Display (hex dump) a range of memory" and
  `dump data using Motorola S-records` (`0xaae7d`, `0xaaef0`) — can emit
  flash/RAM contents as S-records over serial (slow but independent of
  the network).
- `mcopy` (copy memory), `lspci`/`pci2|4`, `settings`.

## Hardware protocol context (from the GPL kernel driver)

The SPI controller is PCI `8086:08A0` (BAR0 = CSR registers, BAR1 = XIP
window; on the AS-202TE the ADM boot log shows BAR0 `0xdffe0100`,
BAR1 `0xd8000000`). Register map from `drivers-ce/spi/ce5xx_spi_flash.h`:
`MODE_CONTL_REG=0x0`, `ADDR_SPLIT_REG=0x4`, `CURRENT_ADDR_REG=0x8`,
`DATA_COMMAND_REG=0xc`, `HIGH_EFFICY_CMD_DATA=0x20`, `TRS_PAR=0x24`,
`OPCODE=0x28`; legacy-mode transfers carry at most 3 data bytes per
`DATA_COMMAND` write. The ADM kernel uses this same controller for the
`fwupdate` flash writes — a path already byte-verified in the L2
simulator (`captures/23/24`).

## What this RE does and does not establish

Established:
- exact `spi_flash` argument syntax and error paths (matches the runbook);
- the shell/aux command inventory, including extra read-only tools
  (`ord`, `dump -s`, `mcopy`) usable during the rehearsal;
- the two-copy sparse image structure and that stage-1 materializes the
  runtime image (`VERIFY_S2`).

Not established (requires the runtime image, i.e. hardware):
- the low-level `spi_flash wr` internals: erase granularity, whether the
  command self-verifies after write, and interruption behavior mid-write.
  These remain covered by the runbook's read-back-with-`md5` procedure
  (`spi_flash rd` + `md5` after every write), which does not depend on
  self-verification.

## Follow-up (optional, after the rehearsal, read-only)

At the CEFDK `shell>` prompt, `ord`/`dump -s` can read the materialized
runtime image out of RAM (find the load address via `mfh list` +
`s1` behavior), which would allow completing the low-level RE offline.
This touches nothing on flash.


## QEMU harness: running the real spi_flash handler (capture 38)

`sim/cefdk-harness/` is a bare-metal multiboot harness (32-bit protected
mode, no OS) that loads the reconstructed runtime segments at their VMAs
and calls the REAL shell command handler:

- S1 @ 0xF0000, helpers @ 0xC0000, shell @ 0x800000 (from
  `sim/cefdk_runtime.py`).
- **Paging workaround**: QEMU maps `0xC0000..0xFFFFF` as ROM (option
  ROM/BIOS); the CEFDK memory map has RAM there. The harness enables 4KB
  paging (4MB PSE pages above 4MB): `0xC0000..0xEFFFF -> 0x200000` and
  `0xF0000..0xFFFFF -> 0x240000`.
- The hardware probe `0xeaf8a` (device registry is built by S1 boot init;
  not present here) is patched with a 14-byte stub returning a synthetic
  SPI flash ID, so the handler proceeds to argument parsing.
- The CEFDK libc console stream is lazily opened via `0xdb46c`
  (`open("/dev/tty")`, fd in `0xcb3c4`) — invoked by the harness.

Result (capture 38, `sim/cefdk-harness/run_harness.sh` -> `RESULT: PASS`):
the harness invokes the real handler (`0x813eef`) four times:

| argv | rc | serial output (from the real CEFDK code) |
|---|---|---|
| `spi_flash` (argc=1) | 1 | `Usage:` + the two usage lines |
| `spi_flash info` | 1 | `Coming soon! Please be patient. :-)` |
| `spi_flash rd zzz 0x200000 0x10` | 3 | `Invalid SPI NOR addr in bytes: 'zzz'` + `parseNum(argv[2], &addr, "SPI NOR addr in bytes") failed` |
| `spi_flash wr 0x0 0x200000 zzz` | 3 | `Invalid size to write in bytes: 'zzz'` + `parseNum(argv[4], &size, "size to write in bytes") failed` |
| `spi_flash rd 0x0 0x500000 0x10` | 1 | (no message) buffer at 0x500000 == virtual flash bytes (RD-MATCH) |
| `spi_flash wr 0x10 0x500000 0x4` | 1 | virtual flash at 0x10 updated from buffer (WR-MATCH) |

For the rd/wr data paths the harness replaces the low-level flash
backend functions (`0xeaef7` read / `0xeaeb2` write, which need the S1
device registry) with tiny stubs that copy to/from a virtual flash buffer
at 0x300000; the handler's real argument parsing, dispatch and return
path run unmodified. The success checks are DRAM comparisons in the
harness (`RD-MATCH`, `WR-MATCH`).

The error paths exercise the real `rd`/`wr` branches (compare argv[1]
against "rd"/"wr", argc==5, parseNum with its printf format) - all
through the real libc printf with the write hook redirected to COM1.

Console capture (SOLVED): the CEFDK libc stream ops table lives at
`0xcb3b0` and its write hook at `+0xc` (`0xdb374`, a \n-translation
wrapper). The harness replaces that pointer with its own `my_write`
(outb to COM1) - then the real printf emits on the QEMU serial. Observed
output from the real handler (capture 38):

    Usage:
      spi_flash <info>  -- print basic info of SPI Flash
      spi_flash <rd|wr> <addr> <buffer> <size>  -- read/write data from/to SPI Flash
    Coming soon! Please be patient. :-)

(usage from `argc=1`, then the `info` reply; both return rc=1).

Open items:
- the real device path (unpatched probe + `0xeaba4` device registry at
  `0xd4b8c` + full `0xea765`/`0x616` logic + SPI controller model) is not
  emulated: the harness stubs the hardware boundary instead (probe
  0xeaf8a; read/write 0xeaef7/0xeaeb2 -> virtual flash at 0x300000).
  Remaining work if a full-fidelity emulation is wanted: fabricate the
  S1 device structure (`[0xd4b8c]`, capacity `+0x1c`, `+0x20`/`+0x24`,
  callbacks `0xeabd1`, `0xe9d58`, `0xea10f`) and a SPI controller model.
