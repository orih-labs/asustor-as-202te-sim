# Prior ASUSTOR NAS reverse-engineering work (literature review)

Survey done on 2026-12-29 (GitHub search + web search). Focus: what exists
for ASUSTOR in general and what is directly applicable to the **AS-202TE**
(CE5315/Evansport, 16 MB SPI NOR, CEFDK/MFH, ADM 3.5.9 i386).

## 1. Same family (AS-202T / AS-204TE / CE5300) — most relevant

### mologie — "Reviving an ASUSTOR NAS" (AS-202T, 2018)
https://mologie.github.io/blog/hardware/2018/03/01/reviving-an-asustor-nas.html
- Same base model AS-202T/AS-202TE (i686, internal flash with mini-OS, full
  rootfs on disk).
- `.img` = 21-line header (`tail -n+21`), tar with `initramfs`.
- Mini-OS has SSH (root/admin), `fwupdate`, `libnasman.so`, `libmfh.so`.
- `fwupdate`/`libnasman` = update logic; `libmfh` writes the internal flash;
  **no documented recovery method** if the flash is corrupted.
- Base of our understanding and source of the brick-risk warning.

### liwei/asustor-kbl — kexec bootloader for AS-204TE
https://github.com/liwei/asustor-kbl
- Kernel 3.4.26 + minimal BusyBox initramfs that looks for `/boot/bzImage`
  and `/boot/cmdline` on `/dev/sda1`/`/dev/sdb1` and runs `kexec`.
- Loaded via the **CEFDK** console:
  `mfh list`, `ymodem 0x200000`, `bootkernel -b 0x200000 "console=tty0 console=ttyS0,115200"`.
- **This is the direct path for the kexec USB bootstrap for Alpine** (same
  CE5310/CE5315 SoC, same 16 MB flash, same AS-2xx family).
- Contains ASUSTOR patches in the `e1000` driver and `kbl_defconfig` (USB 2.0,
  kexec, ext4, bzImage).

### liwei/asustor-linux-3.4.26 — ASUSTOR AS-204TE kernel
https://github.com/liwei/asustor-linux-3.4.26
- Copy of ASUSTOR's 3.4.26 kernel with AS-204TE platform patches/boards (same
  kernel as AS-202TE): base for porting drivers to a modern kernel
  (e1000/PHY, CE5300 GPIO, SATA, etc.).
- `asustor-kbl` was derived from it.

### liwei/asustor-xpenology — Synology 3.10.35 kernel for AS-204TE
https://github.com/liwei/asustor-xpenology
- 3.10.35 kernel (Synology base) adapted to AS-204TE.
- Includes `drivers/spi/ce5xx_spi_flash.c` /
  `drivers/spi/ce5xx_spi_slv.{c,h}`: Intel GPL driver for the **CE5300/CE2600
  SPI flash controller**.
- Relevance: ready source to expose/read/write SPI NOR via MTD in Linux;
  useful for dump/recovery and L3 (flash emulation), although 3.10 is also old.
- `SynoBuildConf` shows a cross-compiled build (x86 32-bit `cedarview` etc.).

## 2. Same CE5310/CE5335 SoC, another board (Control4) — openHC

### openHC — CE5310/CE5335 on Linux 7.3.3 (2026)
https://telaak.dev/openHC/ (repo: https://github.com/The1TrueJoe/openHC)
- Documents CEFDK, MFH (offset 0x80000, `kernel`/`ramdisk`/`script` items,
  SHA-256), 16 MB S25FL127S SPI NOR, `bootlinux` copy window (~7.4 MB),
  `pci=realloc,nocrs`, `ttyS0` 115200 console and CE5300 quirks (8x UART,
  `gpio-intelce`, PXA I2C, `pwm-ce5300` fan/PWM, `spi-ea-ce5xx` SPI NOR,
  e1000, SGX545).
- **Same SoC**, but a Control4 board (no SATA/AS-202TE). Proves a modern
  kernel runs on Evansport; drivers/patches are adaptable, but ASUSTOR board
  support is still needed (DT/ACPI, SATA, RTL8211E PHY, AU6004T LEDs/fan).

## 3. AS-6xx / AS31xx family (UEFI/GRUB, x86_64) — different approach

### mafredri/asustor_as-6xxt + asustor-platform-driver + lcm
https://github.com/mafredri/asustor_as-6xxt
https://github.com/mafredri/asustor-platform-driver
https://github.com/mafredri/lcm
- AS-604T -> Debian: firmware has EFI + `asloader.efi` (GRUB) in internal
  flash; disable it by renaming `asloader.efi` and boot Debian from USB
  (`/boot/asloader.efi` + GRUB, `console=tty0 console=ttyS0,115200n8`).
- `asustor-platform-driver`: kernel module for LEDs/buttons/fan (IT87/GPIO)
  on AS-6xx, AS61xx, AS62xx, AS66xx, AS67xx, AS54xx, FS67xx (does NOT cover
  AS-20xx/30xx).
- `lcm`: serial LCD/button protocol via `/dev/ttyS1` (lcmd); Go
  reimplementation for Debian/TrueNAS.
- **Does not apply to AS-202TE boot** (no EFI/GRUB, uses CEFDK/MFH), but is a
  reference for replacing `emboardmand`/fan/LEDs in userspace and for
  understanding `lcmd`/`ttyS1`.

### rgsilva.com — ASUSTOR firmware RE (AS3104T, ADM 3.5.4) parts 1 and 2
https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-1/
https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-2/
https://github.com/rgsilva/asustor-tools
- Boots ADM in QEMU x86_64; AS3104T uses an **ADATA 512 MB USB DOM with GPT +
  EFI + GRUB**; `.img` extracted by `dd`/`binwalk`; initramfs patched with
  dummies (`nasmand`/`stormand`) and later `LD_PRELOAD`
  (`Is_System_Disk_Available`, `Probe_Booting_Device`, `Probe_Nas_Pch`,
  `Probe_Nas_Attribute`).
- Documents shared memories: `.nas.summary` 0x3a18, `.nas.diskstat` 0xee0,
  `.nas.partstat` 0xff0; `_T_NAS_PROP_` at +0x0c, SATA count at struct+4
  (file +0x10), model at +0x84; `Create_Nas_Summary` lives in `nasmand`.
- `asustor-tools` only has `fan-control.c` + `build.sh` (fan control via
  `libnhal`; links against all NAS `.so` files).
- **Did not publish custom firmware installation on real hardware**; part 2
  ends with the installer failing in the patched environment.

### ruza.eu — AS3102T -> Debian 13 (2026)
https://ruza.eu/articles/asustor-as3102t-debian.html
- AS3102T (Braswell, Insyde UEFI, ADATA 512 MB USB DOM, IT8728F, serial ttyS0
  115200). Detailed migration guide to Debian: BIOS/UEFI, live USB, fan via
  `it87`, LEDs via GPIO/IT87, `emboardmand` replaced by scripts, RAID/mdadm,
  serial console tweaks.
- **Does not apply to AS-202TE boot** (UEFI vs CEFDK), but is the best
  post-install reference (fan/LEDs/serial) for ASUSTOR.

### Others (new EFI models)
- Reddit r/asustor "Quick guide on how to install a Alternative OS on
  Asustor NAS" and "Installing Alternate OSs on ASUSTOR NAS" series
  (TrueNAS/UnRAID on Flashstor/Lockerstor Gen2/AS54xx): all use
  UEFI/GRUB/asloader.efi on newer models, not the AS-202TE CEFDK.
- CVE-2026-6643/6644 (ADM 5.1.x, web RCE) and exploit repos: security context,
  not boot/install.

## Gap covered by this project

No work found describes **installing/using modern Linux on the AS-202TE
(CE5315, SPI NOR/CEFDK)**. Existing work:
- RE of the same model/family: mologie (AS-202T), liwei (AS-204TE: kbl,
  3.4.26 kernel, xpenology with CE5300 SPI driver);
- modern CE5300 SoC: openHC (Linux 7.3.3, CEFDK/MFH/SPI);
- x86_64 UEFI/GRUB models: mafredri, rgsilva, ruza.eu (not applicable to
  AS-202TE boot, but useful for fan/LED/serial and VM/LD_PRELOAD techniques).

Next practical uses of those sources:
1. Adapt `asustor-kbl` + `liwei/asustor-linux-3.4.26` to generate the i386
   bootstrap (CEFDK YMODEM -> kexec) for Alpine on USB.
2. Port `drivers/spi/ce5xx_spi_flash.c` (xpenology) and openHC patches to a
   modern kernel to get MTD access to SPI NOR in Linux.
3. Use LD_PRELOAD/mocks in the style of rgsilva for L2/L3 (already partially
   applied in our simulator; MTD mock completed and used by `l2update.py`).

## This project's own RE map

`docs/ADM-REVERSE-ENGINEERING.md` consolidates what was confirmed/added on
top of the work above for the AS-202TE (boot/service graph, hardware control
paths, storage/shared memory, web/auth, update/recovery and Alpine gaps).

## UART / serial pinout in ASUSTOR guides (note)

No guide publishes the UART header pinout for the **AS-202TE**. What exists:
- `mafredri/asustor_as-6xxt` issue #3:
  unlabelled headers; AS-604T `J6` reportedly `TX, GND, RX, VCC` (author
  himself says TX/RX could be swapped); AS6204T J2/J3 (uncertain); AS1002T has
  3.3 V TTL UART; ASUSTOR's official adapter uses MAX3232/TRS3232 (RS-232
  conversion) but board pins are **3.3 V TTL** (3.3 V measured by another
  user). Someone reports having **fried the serial port of an AS1002T** using
  a USB-TTL adapter with wrong pinout/voltage.
- `ruza.eu` (AS3102T): only states `ttyS0` 115200 8N1, no header pinout.
- `rgsilva.com`: does not document pinout.
- Reddit (newer AMD models, e.g. FS6806X): 4-pin header `RX, GND, TX, VCC`,
  3.3 V — not valid for AS-202TE.
- Conclusion for AS-202TE (J1 2x4, 1 known GND): TX/RX/GND mapping had to be
  found by measurement + read-only capture with a 3.3 V adapter and no VCC;
  the burn history recommends a series resistor and never connecting the
  adapter TX before finding the board TX.

Update 2026-12-30: the serial console was decoded using the FT232R bit-bang
method with inverted polarity (see `docs/serial-console/`). J1 itself may not
be the console header; the exact header/pin numbering used still needs to be
documented from the user's wiring.
