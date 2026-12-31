# Verified factory flash layout (16 MiB SPI-NOR, S25FL129P1)

Source: full 16 MiB read-only dump of `/dev/mtd0` taken from the ADM root shell
via USB (md5 `cd6b44232b43cbe78a68b49bb57b53ca`, verified by the user on-device
and after transfer). Analysis offline. The dump itself is NOT committed (vendor
firmware + device identifiers).

## Verified layout

| Region | Offset range | Size | Content (verified by byte inspection) |
|---|---|---|---|
| Boot chain | `0x000000`–`0x080000` | 512 KiB | CEFDK/BIOS + RedBoot ("RedBoot said FLASH 0x00000000-0x80000"); CEFDK strings at `0x01936F`, `0x067D35`–`0x072F0F`; RedBoot `spi_flash`/shell strings at `0x06B2xx` |
| Params / boot-support | `0x080000`–`0x170aae` | ~942 KiB | **autoscript** at ~`0x080800` (exact lines executed at boot: `spi_flash rd 0x00170aae 0x00200000 0x0027c730`, `spi_flash rd 0x003ed1de 0x02000000 0x00c12278`, `bootflash`); **bootprop table (2 copies)**: `0x080184` = kernel flash offset `0x170aae` (LE), `0x080188` = kernel size `0x27c730` (LE), `0x0801a8` = initramfs size `0xc12278` (LE); second bootprop copy at `0x0b65f4`/`0x0b65f8`/`0x0b65fc`; RedBoot `fis`-command strings at `0x0a9f0c`–`0x0ad036` (incl. `kernel ckusm` format string — checksums are COMPUTED at runtime, not stored); `bl_params` binary table at `0xb15f0`; CEFDK-shell usage strings at `0x0dc1xx` |
| Kernel | `0x170aae`–`0x3ed1de` | ~2.6 MiB | starts with a **16-bit boot stub** (`EA 05 00 C0 07` far jump, segment setup, `int 0x10`) — not a `MZ` bzImage header |
| Initramfs | `0x3ed1de`–`0xffff66` | ~12.6 MiB | starts with **XZ magic** `FD 37 7A 58 5A 00` ("7zXZ") — not gzip |
| Tail | `0xffff66`–`0x1000000` | ~3.5 KiB | unused |

## Key findings

1. **NO MFH (magic `DEADD00D`) anywhere in the factory flash** — searched both byte
   orders. This matches the boot log: CEFDK said `Searching 8051 FW in MFH...`
   and fell back to the default; RedBoot reported a `FLASH configuration
   checksum error or invalid key`. **The factory layout does NOT use the
   fwupdate/MFH layout that the official `.img` implies.**
2. The boot chain at factory state is: CEFDK/BIOS → autoscript (`0x080800`) →
   loads kernel+initramfs to RAM → `bootflash` → RedBoot reads bootprop →
   checksums computed at runtime → kernel booted.
3. The `bootprop` structure holds kernel flash offset + size and initramfs size
   (initramfs flash offset is derived: `kernel_off + kernel_size`).
4. The initramfs is XZ-compressed (`FD 37 7A 58 5A 00`), not gzip — relevant for
   any unpacking tooling (`xz -d`, not `gunzip`).

## Implications for the simulator (L2/L3) — IMPORTANT

- The `l2update.py` reconstruction (MFH-based, from the official `.img`)
  models what `fwupdate` **writes on an update**, but **differs from the
  factory layout verified here**.
- Before any real update with a custom `.img` (the `l2bootstrap` flow),
  verify WHERE `fwupdate` writes the autoscript and bootprop vs. where the
  CEFDK boot reads them (`0x080800` autoscript, `0x080184` bootprop copy 1).
  A mismatch between the fwupdate-written layout and the CEFDK factory boot
  path is a potential brick vector — now testable precisely in L2 using this
  dump as the ground-truth base image.
- Suggested next step: replace the L2 synthetic flash with `mtd0.bin` (the
  verified factory dump) as the base for `l2test.py`/`l2update.py` runs.
