# Next hardware steps: verify TX and take a read-only flash dump

The serial RX path is proven; the boot log shows an interactive root console at
the end of ADM boot (`Please press Enter to activate this console.`), plus the
CEFDK shell and the RedBoot `shell>` prompt earlier. The immediate goal is a
**full read-only 16 MB dump of the SPI flash** (`/dev/mtd0`) before any write
or custom `.img` test on real hardware.

Safety rules for this phase:

- Do **not** run any flash write/erase commands from RedBoot/CEFDK or ADM:
  avoid `fconfig`, `spi_flash wr`, `fis init`, `fwupdate fwupdate`, `mtd_debug
  write`, `flash_erase`, etc.
- Only *reading* `/dev/mtd0` is needed. Do not disconnect/reconnect wires while
  powered; keep adapter VCC disconnected.
- Do not commit the raw dump to the public repo: it contains vendor firmware
  and device-specific identifiers (MAC/UUID). Keep it outside git.

## 1. Check the TX path and reach the root shell

1. Close PuTTY/any program holding COM4.
2. From the repo `scripts/` directory on Windows:
   ```powershell
   .\inverted-uart.ps1 terminal -SessionLog session.txt
   ```
3. Reboot the NAS (or wait until boot completes). At
   `Please press Enter to activate this console.` press Enter.
   - If a shell prompt appears (BusyBox/ash, usually `~ #` or `/ #`), TX works.
   - If typed keys do not appear at all: check that adapter TX is wired to the
     board RX pin (the console needs both directions, not only board TX ->
     adapter RX). Keep the same 3.3 V / common GND / no VCC rules; a 1 kΩ
     series resistor on the adapter TX line is recommended.
   - Note the exact header/pin mapping you are using and add it to this repo.
4. Before touching bootloader shells, test a harmless command:
   ```sh
   id
   cat /proc/cmdline
   cat /proc/mtd
   ls -l /dev/mtd*
   cat /sys/class/mtd/mtd0/name /sys/class/mtd/mtd0/size /sys/class/mtd/mtd0/erasesize
   ```
   Expected: `mtd0` is `s25fl129p1`, 16 MB (`0x1000000`), erasesize 64 KB.
   Also record `busybox | head -5` or `busybox --list` if you are unsure which
   applets exist (`busybox base64`, `busybox gzip`, `busybox dd` work even if
   symlinks are not installed).

Alternative dump path (new, 2026-12-30): the stage-1 USB bootstrap now has
both the SPI-NOR/MTD drivers and a `dumpflash` helper (`bootstrap/init`,
`bootstrap=dumpflash` mode): it reads the largest `/dev/mtd*` read-only and
either streams `base64(gzip(...))` between `___DUMP_BEGIN/END___` markers
(same format this procedure uses) or writes a `.bin` + `.sha256` to a
separate rw USB stick (`dumplabel=DUMPUSB`). It is QEMU-logic-tested only
(`scripts/test_bootstrap_dump.sh`) — validate on hardware after the primary
ADM-shell dump, never as the first recovery attempt.

Optional: if opening `/dev/mtd0` is blocked by ADM's MTD access gate, the
updater uses the kernel proc hook (this does not modify flash):
```sh
echo enable_mtd_access > /proc/mtd_access
```

## 2. Dump the flash (no extra hardware, ~30 min over serial)

At 115200 8N1 the console carries ~11.5 KB/s; gzip+base64 of the 16 MB flash is
roughly 15-20 MB of base64, so expect ~25-35 minutes.

In the interactive terminal, first disable echo so the command itself is not
mixed into the output:
```sh
stty -echo
```

Then start the dump:
```sh
echo ___DUMP_BEGIN___; busybox dd if=/dev/mtd0 bs=65536 2>/dev/null | busybox gzip -9 | busybox base64; echo ___DUMP_END___
```
(or prefix each applet with `/bin/busybox` if they are not on `PATH`).

Wait for `___DUMP_END___` to appear, then re-enable echo if you want to keep
typing interactively (`stty echo`). Let the `terminal` tool write
`session.txt` (or copy the PowerShell console output to a text file). Do not
close the terminal while the base64 output is still flowing.

Alternative without gzip/base64: if a spare USB drive is available, mount it
from the root shell (check `cat /proc/partitions` first, never write to the
internal/SATA disks) and copy the raw device:
```sh
mkdir -p /mnt/usb
mount /dev/sdX1 /mnt/usb
busybox dd if=/dev/mtd0 of=/mnt/usb/as202te-flash.bin bs=1M
sync
umount /mnt/usb
```
This is much faster and avoids serial corruption; keep both methods in mind if
the serial dump fails gzip integrity checks.

## 3. Decode and verify the dump offline

```bash
python3 sim/tools/parse_serial_dump.py session.txt --out /tmp/opencode/as202te-flash.bin
python3 sim/tools/mfhtool.py verify /tmp/opencode/as202te-flash.bin 0x80000
python3 sim/tools/mfhtool.py show   /tmp/opencode/as202te-flash.bin 0x80000
```

`parse_serial_dump.py` extracts the largest `___DUMP_BEGIN___`..
`___DUMP_END___` block, ignores tool markup (`<TX:...>`, lacuna lines),
base64-decodes, gunzips, verifies the 16 MB size, prints SHA-256/MD5 and parses
the MFH at `0x80000`. If gzip fails, the serial stream was corrupted (lost
samples / interleaved prompt); recapture or use the USB-drive method.

## 4. What to compare in the real MFH

The reconstructed layout (from the boot log + L2 simulation) predicts:

| Entry | Type | Offset | Size |
|---|---|---|---|
| `bl_params` | `0x0e` | `0x0b15f0` | `0x00080000` |
| `script` | `0x15` | `0x170a04` | `0x000000aa` (inferred) |
| `kernel` | `0x07` | `0x170aae` | `0x0027c730` |
| `ramdisk` | `0x0b` | `0x3ed1de` | `0x00c12278` |

The real dump will reveal the still-unknown entries in
`0x80800..0x0b15f0` and `0x1315f0..0x170a04` and the trailing `0xaa` bytes at
`0xffff56..0x1000000`. Update `mfhtool.py`/docs with the real values, and verify
whether every MFH copy's SHA-256 matches.

Expected sanity facts from the serial boot log:

- Boot prop/checksums at `0xb65f0` (`bl_params+0x5000`): kernel size
  `0x27c730`, initramfs size `0xc12278`, kernel checksum `0xea0bea54`,
  initramfs checksum `0x84d2a85d`, builtin checksum `0x61a19685`.
- Script entry at `0x170a04` contains the `spi_flash rd ...` / `bootflash`
  autoscript.
- The 4 MFH copies at `0x80000` should be valid SHA-256-signed copies
  (`mfhtool.py verify ... 0x80000`).

Once this dump exists and recovery/restore is understood, the external-boot
experiments (custom `.img` with kexec bootstrap or a first write test) can be
planned with a real backup in hand.
