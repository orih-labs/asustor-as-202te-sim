# AS-202TE recovery runbook (SPI-NOR restore)

How to restore the verified factory flash image on the AS-202TE **before**
any custom update is attempted on the real device. This is the gate the
project docs reference ("do not write real SPI flash until a full dump/backup
and a proven recovery path exist").

All commands quoted here are taken from the **verified factory dump**
(`local-runs/mtd0.bin`, md5 `cd6b44232b43cbe78a68b49bb57b53ca`, gitignored):
the CEFDK shell binary itself lives in `0x000000..0x080000` and its usage
strings prove the exact syntax below. Evidence offsets are given for each
command; you can re-check them with:

```bash
python3 - <<'PY'
d = open('local-runs/mtd0.bin','rb').read()[:0x80000]
print(d[0x6b26f:0x6b290].decode('ascii', 'replace'))   # spi_flash usage
print(d[0x765a8:0x765d0].decode('ascii', 'replace'))   # ymodem usage
PY
```

## 0. Preconditions

- **Backup exists and is verified**: `mtd0.bin` (16 MiB) with the md5 above,
  stored off-device (not only on the NAS).
- Serial console **RX** works (boot log decodes) and **TX** is confirmed
  (Enter at the ADM console prompt). TX is required for recovery option A,
  because you must send a key at the CEFDK prompt and type commands.
- 3.3 V FT232 wiring rules from `docs/serial-console/`: never connect adapter
  VCC; common GND; ~1 kΩ in series with adapter TXD.
- The CEFDK **shell is only entered on purpose** (press a key at
  `Hit a key to start the shell...`, string at dump `0x67cf3`). Every other
  shell on this box (RedBoot `shell>` after `bootflash`, ADM root shell) is
  not a place to experiment.

## 1. Option A — restore over serial using the CEFDK shell

The CEFDK shell speaks plain ASCII on the same inverted 115200 8N1 console
(`shell> ` prompt, dump `0x755c8`). Command syntaxes used below (dump
evidence offsets):

| Command | Usage string | Offset in dump |
|---|---|---|
| `spi_flash <rd\|wr> <addr> <buffer> <size>` | SPI Flash read/write (flash addr ↔ RAM buffer) | `0x6b26f` |
| `ymodem <buf> [<port> [baud]]` | YMODEM file upload to RAM | `0x765a8` |
| `tftp <get> <dst ip> <buffer> <file>` | TFTP download to RAM | `0x76de5` |
| `ip set <ip> <mask> <gw>` / `ip info` | CEFDK static IP | `0x76b26` |
| `md5 <src> <size>` | MD5 of a RAM region | `0x68cea` |
| `sha <src> <size> <SHA1\|SHA224\|SHA256...>` | SHA of a RAM region | `0x68dc9` |
| `bootflash [ID]` | boot RedBoot from flash | `0x6871b` |
| `bootkernel [-id\|-b\|-f\|-l\|-h] "<cmd>"` | boot a kernel (flash/RAM) | `0x68ab1` |
| `script on\|off\|info` | automatic boot script switch | `0x763a1` |
| `mfh info\|list\|add\|delete\|...` | Master Flash Header management | `0x73ef7` |

Procedure (full-image restore — recommended when using TFTP):

1. **Interrupt the boot** with any key at `Hit a key to start the shell...`
   (this needs adapter TX). You land at `shell>`.
2. **Load the 16 MiB backup into RAM** at `0x02000000` (the same RAM area the
   factory initramfs uses, per the factory autoscript/sysparam). Choose one:
   - **TFTP (fast, ~1–2 min at 100 Mbit)** — preferred. Run a TFTP server on
     a LAN host serving `mtd0.bin`, then:
     ```text
     ip set 192.168.x.10 255.255.255.0 192.168.x.1
     tftp get 192.168.x.20 0x02000000 mtd0.bin
     ```
     (`tftp <get> <dest IP address> <buffer address> <file name>`, dump
     `0x76de5` — note the argument order: *server IP*, *RAM buffer*).
   - **YMODEM (no LAN needed, ~35–45 min at 115200)**:
     ```text
     ymodem 0x02000000
     ```
     then send `mtd0.bin` with a YMODEM sender (e.g. ExtraPuTTY/sz). The
     inverted-uart bit-bang tool currently does not implement YMODEM
     transfer; use a terminal that can send files over the (already
     confirmed) adapter RXD/TXD path, or add YMODEM support to
     `inverted-uart.ps1` first.
   - **Serial S-records fallback** — the shell also has RedBoot-style
     `dump [-s]` (S-records) and `ord`/`mcopy` commands (see
     `docs/CEFDK-RE.md`); usable to *read back* content over serial when
     the network path is broken.
3. **Verify the RAM copy** before writing anything:
   ```text
   md5 0x02000000 0x01000000
   ```
   must print the backup md5 `cd6b44232b43cbe78a68b49bb57b53ca`
   (or your dump's md5).
4. **Write the whole image back**:
   ```text
   spi_flash wr 0x00000000 0x02000000 0x01000000
   ```
   (`spi_flash wr <flash addr> <RAM buffer> <size>`, dump `0x6b26f`).
5. **Verify the flash** by reading it back to RAM and hashing:
   ```text
   spi_flash rd 0x00000000 0x02000000 0x01000000
   md5 0x02000000 0x01000000
   ```
   The read-back + `md5` step is mandatory: the reverse engineering of the
   shell (`docs/CEFDK-RE.md`) confirmed the argument syntax, but the
   low-level write internals (erase granularity / self-verification) are
   not statically visible in the stored image — do not trust the write
   without the independent read-back hash.
6. Power-cycle. The NAS boots the factory kernel/initramfs.

Region-level fallback (if the full-image write is interrupted): rewrite only
the regions a failed custom update can touch, keeping `0x000000..0x080000`
(CEFDK/RedBoot) untouched:

```text
spi_flash wr 0x00080000 0x02000000+0x080000 ...   # MFH (4 signed copies, 0x800)
spi_flash wr 0x00080800 ...                      # autoscript (0x800)
spi_flash wr 0x000b65f0 ...                      # sysparam block
spi_flash wr 0x00170aae ...                      # kernel  (0x27c730)
spi_flash wr 0x003ed1de ...                      # initramfs (0xc12278)
```

Each with its exact size from `captures/21_flash-layout-verified.md`,
verifying with `md5` after each read-back. Note the "bootprop" fields live
inside the **signed MFH copy 0** (fields at `0x80170..0x801df`, SHA-256 of the
copy at `0x801e0..0x80200` — exactly the blob fwupdate rewrites), so a partial
restore must restore the whole `0x080000..0x080800` MFH region, not
bootprop-only.

Do **not** use on this box without explicit intent: `mfh init`,
`expflash norBlockErase` (expansion-bus NOR, dump `0x687c5`), `emmc` commands,
and RedBoot `fconfig` (its factory config already reports a checksum warning
in the boot log).

## 2. Option B — external SPI programmer (independent of the board)

If the console itself is lost (wrong flash write kills boot), recovery is
still possible with an SPI programmer on the SOIC package of the
`S25FL129P1` (16 MiB, verified by the factory boot log):

- Board **powered off and mains disconnected**; take ESD precautions.
- Programmer must be **3.3 V-safe**. Many cheap CH341A clones drive
  MOSI/CS/VCC at 5 V — that is outside the flash spec (2.7–3.6 V) and can
  damage it. Use a 3.3 V-modified CH341A, an FT232H-based programmer, or an
  SPI-capable board you trust; verify VCC with a multimeter before touching
  the chip.
- Clip (SOIC-16 test clip for the flash package) + jumper wires, or desolder
  onto a socket (soldering is the more reliable option if the clip fails).
- `flashrom -p <programmer> -r backup-check.bin`, compare md5 against
  `mtd0.bin`, then `flashrom -p <programmer> -w mtd0.bin` and re-read +
  md5 again.
- Reference: factory flash on this board is also readable from the ADM shell
  (`/dev/mtd0`, `enable_mtd_access` per `docs/serial-console/NEXT-STEPS.md`),
  which is how the verified dump was taken.

## 3. Option C — stage-1 `dumpflash`/restore (planned, not yet implemented)

The stage-1 bootstrap kernel now has `ce5xx-spi-flash` + `MTD_M25P80` and a
`bootstrap=dumpflash` mode (read-only). A future init mode will also write a
restore image to the MTD from USB; it is documented as a candidate in
`docs/ADM-REVERSE-ENGINEERING.md` §2.5 and in
`docs/serial-console/NEXT-STEPS.md` — do not rely on it until implemented and
tested.

## 4. What this runbook does NOT cover (yet)

- The stage-1 bootstrap flash payload has been proven to boot in QEMU
  (`captures/25/26_...`), but the **CEFDK loader** (the code that reads the
  autoscript/bootprop from flash and boots the kernel) is proprietary and not
  emulated — hardware validation of a custom update still requires: (a)
  verified backup in hand, (b) recovery option A or B rehearsed, (c) one
  carefully observed real update attempt.
- Widespread advice from the prior art (`mologie`, `liwei/asustor-kbl`,
  `openHC`) matches the command set found here: serial access + a flash
  backup is the recovery path; nothing else is proven.

## 5. Evidence summary (all offsets in the verified factory dump)

| Evidence | Offset |
|---|---|
| `Hit a key to start the shell...` | `0x067cf3` |
| `shell> ` prompt | `0x0755c8` |
| `spi_flash <rd|wr> <addr> <buffer> <size>` usage | `0x06b26f` |
| `usage: ymodem <buf> [<port> [baud rate]]` | `0x0765a8` |
| `usage: tftp <get> <dest IP address> <buffer address> <file name>` | `0x076de5` |
| `usage: ip set <static IP address> <subnet mask> <gateway address>` | `0x076b26` |
| `md5 <src> <size>` usage | `0x068cea` |
| `sha <src> <size> <SHA Mode>` usage | `0x068dc9` |
| `Usage: bootkernel [-id|-b|-f|-l|-h] "<command>"` | `0x068ab1` |
| `mfh info|defrag|init|list|add|...` usage block | `0x073ef7..0x0745ca` |
| `usage: script on|off|info` | `0x0763a1` |
| `Please send a working CEFDK via YMODEM now...` | `0x07538f` |
| `*** Master Flash Header invalid - run "mfh init"...` | `0x06c838` |
