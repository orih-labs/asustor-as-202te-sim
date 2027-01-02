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
- **Adopted/validated (2027-01-01):** openHC's live CE5300 MFH tables and
  `mfh add script` reproduction cross-check our `mfhtool.py` layout
  (4×0x200 copies at `0x80000`, type@+0x00, flags@+0x08, SHA-256 at +0x1e0;
  script type `0x15`, kernel `0x07`). Their "last item type=0 terminator" is
  an 8-byte framing shift, not a real field; their byte-level append result
  is identical to our `append_script()`.  Their warning about re-signing
  after edits (CEFDK checks the hash before serial init) is now enforced in
  `mfhtool.py` selftests and `board_sim.py` after update/rollback.  Their
  `pwm-ce5300.c` (PWM `8086:089f`) was ported to the 7.3.11 pwmchip API in
  `drivers-ce/pwm/` and their EHCI CE5300 quirk series (0014: skip SBRN/
  port-wake config reads, `has_hostpc` + `has_usbmode_ex`) is carried in
  `drivers-ce/ehci/` for the patched Alpine EHCI modules and in
  `bootstrap/patches/kbl-ce5300-ehci.patch` for stage 1; both are
  QEMU-validated and await AS-202TE hardware validation. Their `flasher/`
  Rust modules show a no-serial MFH editing design.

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

## Additional references (survey round 2, 2026-12-30)

Second-pass search for ASUSTOR and CE5300/Evansport-related work. Grouped by
relevance to this project.

### Official ASUSTOR sources (primary, must be cited)

- **ASUSTOR NAS GPL Source (`asgpl` on SourceForge)**
  https://sourceforge.net/projects/asgpl/
  - Official GPL kernel sources and `.config` files published by ASUSTOR.
  - `ADM3.0.0` contains `GPL_linux-3.4.26.tar.bz2` and
    `linux-3.4.26-i386.config` — the official config for the 3.4.26 i686
    kernel family used by AS-2xx/3xx. `ADM3.5.1` and later folders exist too.
  - The `liwei/asustor-linux-3.4.26` mirror used in this project is derived
    from these official sources.
- **ASUSTOR Developer Corner** https://developer.asustor.com/tools
  - Official toolchains, App Central Developer Guides (APKG format) and
    "Kernel GPL source download URL" pages for ADM 4.x/5.x; useful for the
    official build environment expectations and module/kernel-source policy.
- **ASUSTOR forum — ADM 6.6.x kernel `.config` / out-of-tree modules on
  FS6706T** https://talk.asustor.com/t/asustors-adm-6-6-x-kernel-config-stuck-getting-a-custom-driver-to-load-on-fs6706t/45323
  - Documents using the official GPL source + shipped config for module
    builds, the `struct module` mismatch pitfall with generic configs, and
    the ADM rootfs reset-on-reboot behavior (modules must persist on data
    volumes and be reloaded via boot hooks).

### Same SoC (Intel CE5300 "Evansport" family) — other vendors

- **Thecus N2520/N2560/N4560 firmware RE**
  https://github.com/eagleusb/thecus-n2520
  - Thecus OS6 (Fedora-based) on the CE5300 family: kernel 2.6.39 spec,
    board drivers (`thecus_drv_board`, PIC24/PICUART GPIO, PCA9532), the
    same **Etron `etxhci`** USB3 driver, `imgtool`/`ceimggen` boot image
    tooling. The closest public RE of another CE5300 NAS firmware.
  - Hardware background: AnandTech AS-304T review (AS-30xx/CE5335 Evansport)
    https://anandtech.com/show/7887/asustor-as304t-4bay-intel-evansport-nas-review
    and SmallNetBuilder N4560 review (N4560 = N2560 platform + Sil3132
    SATA backplane)
    https://smallnetbuilder.com/nas/nas-reviews/thecus-n4560-reviewed
- **Synology "evansport" (DS214play/DS415play, CE5335/CE5300)**
  - SynoCommunity architecture docs (`evansport` = i686, CE5300)
    https://docs.synocommunity.com/reference/architectures
  - Kernel versions used by Synology on that arch:
    https://github.com/007revad/Synology_Information_Wiki/blob/main/pages/Linux-Kernel-in-each-platform-arch.md
  - Community package-build work on evansport (dotnet/Node/Jellyfin, i686
    constraints): https://github.com/SynoCommunity/spksrc/issues/5941
  - Relevance: another NAS vendor shipping the same SoC with i686 kernels
    and published GPL sources; a comparison point for toolchain/kernel
    expectations on CE5300.
- **QNAP `x86_ce53xx`** — Resilio Sync changelog lists a QNAP architecture
  built on the CE53xx family
  (https://help.resilio.com/hc/en-us/articles/31386579044755-Resilio-Sync-3-0-change-log),
  i.e. another NAS vendor line on the same Intel SoC.
- **Control4 CE5310 boot dump** (same CPU as our AS-202TE log)
  https://github.com/billysimons/control4/blob/master/bootdump.txt
  - Full Linux 5.x boot log of an Intel Atom CE5310 board (Control4
    toolchain, `CE5300 GPIO controller detected`, ACPI CE5300 DSDT).
    Independent confirmation that the CE5310/CE5300 platform boots with the
    generic CE5300 platform/GPIO code present in newer kernels.
- **powervr_sgx — open driver for PowerVR SGX545 (CE5300)**
  https://github.com/The1TrueJoe/powervr_sgx
  - DRM/Mesa stack for the CE5300's SGX545 GPU on modern kernels (OpenGL
    3.1/ES 3.0), no vendor blobs. Relevant if the AS-202TE HDMI/display
    sub-project is ever revived; not needed for a headless NAS.
- **CEFDK sources exist in the wild — not used by this project.** The 2020
  "Intel exconfidential" breach (reported by BleepingComputer, Tom's
  Hardware and linuxreviews) contains `IntelCE-CEFDK RESTRICTED SRC
  4.5.14421.347211` (NDA source, 2014, CE2600-family). Community projects
  openly use it (OpenWRT forum, DPC3848VE/Puma6 port). This project does
  **not** use leaked NDA source: all CEFDK knowledge here comes from RE of
  the user's own verified dump (clean-room) plus the GPL kernel driver.
- **Legitimate source lead: RedBoot is GPL.** The AS-202TE MFH carries a
  `bootloader` entry (RedBoot 1.0023, 128 KiB at `0x915f0`). RedBoot is
  GPL-2.0/eCos - ASUSTOR must provide its sources on request (as it does
  for the kernel via `asgpl`). The shell's resident helper library
  (strcmp/puts/SPI transfer, called by the CEFDK shell) most plausibly
  lives in that RedBoot segment; obtaining those sources legitimately
  would complete the picture for a future QEMU emulation of the runtime.
- **Cross-validation from sibling platforms (public):** the Synology
  DS214play (CE5300) boot log shows the same CEFDK shell command set and
  `mfh list` format; the "Barcelona" mini-NAS wiki (matianfu/winsun_mininas_v1)
  documents the same `mfh init`/YMODEM install flow, the same kbl
  (kernel-as-bootloader) architecture ASUSTOR uses, and the IntelCE SDK
  ISO set (base/gpl/cefdk/...); the OpenWRT DPC3848VE thread (CE2600)
  confirms the autoscript/bootkernel/TFTP/ymodem workflow on the same
  bootloader family.
- **LKML — "Skip SBRN and port-wake reads on Intel CE5300"**
  https://lkml.indiana.edu/hypermail/linux/kernel/2610.3/07869.html
  - Upstream EHCI quirk for CE5300 SoCs (`192e:0101` revision >= 6) from
    Joseph Telaak (openHC author); evidence that CE5300 platform fixes are
    reaching mainline. We apply the two-patch series (`drivers-ce/ehci/`) to
    the Alpine `v7.3.11` EHCI modules and the 3.4.26 stage-1 bootstrap.
- **Debian-on-older-Thecus heritage** (same "replace vendor NAS firmware"
  playbook): N2100 (Intel IOP, RedBoot recovery, Debian packages)
  https://cyrius.com/debian/iop/n2100/ and N5200 Debian install write-up
  https://joshlebo.com/making/2017/05/05/thecusdebian.html

### ASUSTOR ADM reverse engineering / security

- **0day Rubbish — ASUSTOR ADM `music.cgi` command injection RCE**
  https://0day-rubbish.com/blog/asustor-adm-music-cgi-live-command-injection
  - Full RE of ADM 3.5.9.RWM1 (AS602T): shell/tar-polyglot image extraction
    (same format family as our `.img`), initramfs/builtin.tgz layout,
    static analysis of `music.cgi`, `libgeneral.so`, `libapp.so`, the
    `As_System`/`system()` sink and an ADM boot path that resisted full
    QEMU emulation. Excellent reference for ADM image/binaries analysis.
- **CVE-2026-6643 exploit (ADM 5.1.2 `vpnupload.cgi` format-string RCE)**
  https://github.com/mlgzackfly/CVE-2026-6643 — security context for ADM
  releases; not boot/install related.

### Linux-on-ASUSTOR community work (other models)

- **johndavisnz gists — Debian 11 on Nimbustor 2/4 (AS5202T/AS5304T)**
  - Index: https://gist.github.com/johndavisnz/bae122274fc6f0e006fdf0bc92fe6237
    step 1 BIOS/EFI: https://gist.github.com/johndavisnz/3b47df6a255b718b3e910e6331656cf6
    step 2 install: https://gist.github.com/johndavisnz/0d721c0b97615a5720660024f4a5f158
    step 3 it8625e sensors/fan module: https://gist.github.com/johndavisnz/b5aae0236141666a77aac094701d7839
    step 4 fan control script: https://gist.github.com/johndavisnz/06a5e1aabaf878add0ad95669b3a0b3d
  - Generic-intel ASUSTOR models (asmedia SATA + RTL8125 + IT8625E), very
    different boot path (BIOS/EFI), but a complete worked example of
    "ADM -> Debian" on x86 ASUSTOR hardware.
- **bernmc/flashstor-trueNAS-fancontrol**
  https://github.com/bernmc/flashstor-trueNAS-fancontrol
  - Fan control on Flashstor 6/12 Pro Gen 1 under TrueNAS SCALE via
    mafredri's `asustor-platform-driver` (it87 branch) plus boot-time module
    rebuild; good example of appliance-OS fan/LED handling on ASUSTOR
    hardware.
- **mihnea.net — Flashstor Gen 2 (FS6812x/FS6806x) Debian / TrueNAS guides**
  https://mihnea.net/asustor-flashstor-fs6812xfs6806x-experimental-truenas-support
  and https://mihnea.net/asustor-flashstor-gen-2-fs6812xfs6806x-debian-support-and-amd-xgmac-10-gbe-nics-full-kernel-compile
  - Kernel/module compile workflow for replacing vendor drivers on newer
    ASUSTOR models (AMD platform, not CE5300).
- **mafredri platform-driver ecosystem notes**: NixOS packaging thread
  https://github.com/mafredri/asustor-platform-driver/issues/33 and the
  project's own `AGENTS.md`/support docs describing model detection (DMI,
  PCI counts), GPIO tables and the `asustor_it87` lineage from ASUSTOR's
  GPL kernel source. Useful as a template if a CE5300 platform module is
  ever written for this project.
- **Reddit AS-202TE threads** (community demand / anecdotes, not
  documented methods):
  - "Anyone running OMV (or another alternative OS) on ASUSTOR AS-202TE?"
    https://www.reddit.com/r/asustor/comments/1src56h/
    (one user reports OMV-ish alternative OS + working fan on AS-202TE)
  - "ASUSTOR 202TE" https://www.reddit.com/r/asustor/comments/1lvwvxh/
- **"Install alternative OS on ASUSTOR AS1002T"**
  https://unix.stackexchange.com/questions/798769/install-alternative-os-on-asustor-as1002t
  - Newer ASUSTOR models officially allow alternative OS installs (vendor
    tutorials); useful context contrast vs. the AS-202TE's unsupported
    legacy boot.
- **moringa303/asustor-acc-linux**
  https://github.com/moringa303/asustor-acc-linux
  - Unofficial Linux ASUSTOR Control Center (mDNS `_ASUSTOR_ADM._tcp.local`
    discovery, ADM launcher, WoL). Ecosystem tool; also documents the ACC
    discovery protocol.

### What is directly reusable from this round

- **Official `linux-3.4.26-i386.config` (`asgpl`, ADM3.0.0)** — cross-check
  against our bootstrap kernel config (`scripts/build_bootstrap.sh` /
  `kbl_defconfig`) and use as the baseline checklist when porting CE5300
  drivers (I2C_PXA_PCI, GPIO_INTELCE, ce5xx SPI, watchdog) to a modern
  kernel. The ASUSTOR forum thread above documents the official config
  usage policy.
- **Upstream EHCI quirk for CE5300** (LKML patches above, GPL-2.0) —
  implemented for Alpine `v7.3.11` (`out/ce-ehci/ehci-hcd.ko` +
  `ehci-pci.ko`, replacing the stock modules in the CE image) and for the
  stage-1 bootstrap; our boot log shows the three CE5300 EHCI controllers
  (`0000:01:0d.0/.1/.2`) reporting `USB 0.0 started`, the symptom these
  patches fix. Real-hardware confirmation still pending.
- **`billysimons/control4` boot dump** — independent CE5310 boot log on a
  modern kernel; use it to cross-check our CE5300 platform/GPIO/ACPI
  expectations when writing board notes for the modern-kernel port.
- **`eagleusb/thecus-n2520`** — GPL-2.0 board drivers (PIC24/PICUART GPIO,
  PCA9532 LEDs, Thecus hwmon) and the same `etxhci` driver: candidate
  porting references alongside the ASUSTOR 3.4.26 tree. `imgtool`/`ceimggen`
  are alternative boot-image tooling examples (we already have our own MFH
  tooling).
- **`powervr_sgx`** — keep as the reference for the future HDMI/GPU
  sub-project (SGX545 on CE5300 with modern Mesa/DRM).
- **0day-rubbish ADM RE** — independently validates our `.img` extraction
  methodology and is the best public security analysis of ADM 3.5.9;
  reinforces keeping ADM off untrusted networks while it is still running.
- **Debian/TrueNAS playbooks** (johndavisnz gists, bernmc fancontrol,
  mihnea.net guides, Thecus Debian heritage) — templates for the
  real-hardware validation plan (fan/LED/OS replacement), not code to
  vendor directly.

### How this changes the gap statement

Still true: **no published work documents booting modern Linux on the
AS-202TE itself via the CEFDK/SPI-NOR path** (mologie stops at ADM repair on
the same family; openHC is the same SoC on another board; everything else
uses BIOS/EFI or newer ASUSTOR models). But the picture is much less empty
than a naive search suggests: the official `asgpl` 3.4.26 sources, the
Thecus N2520 RE, Synology/QNAP evansport/ce53xx lines, Control4 CE5310 boot
logs and openHC/powervr_sgx give substantial SoC-level ground truth that this
project builds on (and that `docs/ADM-REVERSE-ENGINEERING.md` credits).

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
