# Verified factory flash layout (16 MiB SPI-NOR, S25FL129P1)

Source: full 16 MiB read-only dump of `/dev/mtd0` taken from the ADM root shell
via USB (md5 `cd6b44232b43cbe78a68b49bb57b53ca`, verified by the user on-device
and after transfer). Analysis offline. The dump itself is NOT committed (vendor
firmware + device identifiers).

## Verified layout

| Region | Offset range | Size | Content (verified by byte inspection) |
|---|---|---|---|
| Boot chain | `0x000000`–`0x080000` | 512 KiB | CEFDK/BIOS + RedBoot ("RedBoot said FLASH 0x00000000-0x80000"); CEFDK strings at `0x01936F`, `0x067D35`–`0x072F0F`; RedBoot `spi_flash`/shell strings at `0x06B2xx` |
| Params / boot-support | `0x080000`–`0x170aae` | ~942 KiB | **autoscript** at ~`0x080800` (exact lines executed at boot: `spi_flash rd 0x00170aae 0x00200000 0x0027c730`, `spi_flash rd 0x003ed1de 0x02000000 0x00c12278`, `bootflash`); **bootprop table (2 copies)**: `0x080184` = kernel flash offset `0x170aae` (LE), `0x080188` = kernel size `0x27c730` (LE), `0x0801a8` = initramfs size `0xc12278` (LE); the **sysparam** block at `0x0b65f0` (RAM bases + sizes: kernel `0x200000`/`0x27c730`, initramfs `0x2000000`/`0xc12278` — the exact block fwupdate writes at bl_params+0x5000); RedBoot `fis`-command strings at `0x0a9f0c`–`0x0ad036` (incl. `kernel ckusm` format string — checksums are COMPUTED at runtime, not stored); `bl_params` binary table at `0xb15f0`; CEFDK-shell usage strings at `0x0dc1xx` |
| Kernel | `0x170aae`–`0x3ed1de` | ~2.6 MiB | starts with a **16-bit boot stub** (`EA 05 00 C0 07` far jump, segment setup, `int 0x10`) — not a `MZ` bzImage header |
| Initramfs | `0x3ed1de`–`0xffff66` | ~12.6 MiB | starts with **XZ magic** `FD 37 7A 58 5A 00` ("7zXZ") — not gzip |
| Tail | `0xffff66`–`0x1000000` | ~3.5 KiB | unused |

## Key findings

1. **CORRECTED:** the factory flash **DOES have a valid signed MFH at `0x80000`**
   (13 entries, boot_list [0], 4 copies, SHA-256 OK). My first search looked for
   `DEADD00D` — which is the libmfh *empty-slot sentinel*, **not** the raw header
   magic (raw first dword = 1, per mfhtool.py notes). Verified by running
   `mfhtool.py verify/show` on the dump. The `Searching 8051 FW in MFH...`
   fallback and the RedBoot `fconfig` checksum warning mean other things (8051
   FW entry absent from MFH; RedBoot fconfig area invalid — separate findings).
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

## 2026-12-31 — real fwupdate flow run OVER the factory flash (SIM_FLASH_BASE)

Ran the real `fwupdate fwupdate` (L2, qemu-i386) with the factory dump as the
base flash (`l2update.py` `SIM_FLASH_BASE`). Exit 0. Results:

- MFH entries **unchanged** (same layout; `script` entry reused at `0x080800` —
  Mfh_Write_Autoscript reuses the existing entry, it does NOT relocate it to
  `0x170a04` like on the synthetic 0xFF base — first l2update-run FAILs were
  test-expectation artifacts, since fixed).
- autoscript rewritten **in place** at `0x080800` with the new kernel/initramfs
  offsets (same offsets for the 3.6.0.RAAA test image).
- sysparam at `0x0b65f0` rewritten with the new version string and cksums —
  **exactly where fwupdate writes it; the factory sysparam is at the same
  address** (verified before/after).
- **The CEFDK-visible bootprop at `0x80170`–`0x80200` was NOT touched by
  fwupdate** (before == after, byte-identical). It contains kernel flash
  offset/size and initramfs flash offset/size. OPEN ITEM: identify which boot
  stage consumes it — for custom images with different offsets/sizes this
  structure would go stale (the autoscript carries the new offsets itself, but
  this bootprop may also be consumed somewhere in the CEFDK chain).
- factory bootprop layout (from the before-bytes): `0x80184` kernel flash off
  `0x170aae`, `0x80188` kernel size `0x27c730`, `0x801a4` initramfs flash off
  `0x3ed1de`, `0x801a8` initramfs size `0xc12278` (plus boot_list and other
  fields in `0x80170`–`0x80184`).
- post-update flash saved locally as `mtd0-after-update.bin` (not committed);
  factory-vs-post block diff matches the MFH/script/sysparam/payload regions.
- VERDICT: the real fwupdate handles the verified factory layout coherently;
  combined with the earlier synthetic-base PASS, custom `.img` updates look
  viable. Remaining brick-risk checks: (a) who consumes the CEFDK bootprop at
  `0x80170`; (b) full-chain QEMU boot (L3) with the post-update flash.