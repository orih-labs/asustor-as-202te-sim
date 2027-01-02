# USB kexec bootstrap (L3)

This document covers the stage-1 bootstrap kernel/initramfs built from
`liwei/asustor-kbl` (Linux 3.4.26, i386) and validated in QEMU/L2. It is the
external-boot path described in `docs/MODIFIED-FIRMWARE-PLAN.md`.

## What it does

1. CEFDK/RedBoot (or QEMU `-kernel/-initrd`) boots the stage-1 kernel with the
   external initramfs (`bootstrap/init` + BusyBox + kexec).
2. `bootstrap/init` mounts devtmpfs/proc/sysfs, lets USB storage enumerate and
   searches for the boot partition:
   - `bootuuid=<UUID>` / `bootlabel=<LABEL>` in the kernel cmdline
     (`blkid`/`findfs`/`/dev/disk/by-*`);
   - `bootdev=/dev/sdXN` override;
   - otherwise scans `/dev/sd*` partitions and whole disks read-only.
3. When `/boot/bzImage` and `/boot/cmdline` exist on the mounted partition, it
   runs `kexec -l /boot/bzImage [--initrd=/boot/ramdisk]
   --command-line="$(cat /boot/cmdline)"` and `kexec -e`.
4. The target stage-2 kernel (e.g. Alpine) takes over. If nothing is found or
   kexec fails, it falls back to a BusyBox shell on the serial console.

Expected USB boot partition layout (ext4/vfat, any label/UUID):

```
/boot/bzImage     target kernel
/boot/ramdisk     optional initramfs (cpio.gz/xz or whatever the target accepts)
/boot/cmdline     target kernel command line (single line)
```

## Building

The build needs an `asustor-kbl` checkout. If `KBL_SRC` is not given, the
script clones `https://github.com/liwei/asustor-kbl` into
`third_party/asustor-kbl` (gitignored).

```bash
# 1. build patched Linux 3.4.26 stage-1 bzImage + external initramfs
KBL_SRC=/path/to/asustor-kbl scripts/build_bootstrap.sh out/bootstrap
# 2. optional: package a custom ADM .img (kernel+initramfs+original builtin)
scripts/build_bootstrap_img.sh
# 3. fetch QEMU system emulator + runtime libs into sim/tools/qsys (no sudo)
scripts/install_qemu_system.sh
# 4. run the QEMU USB-scan + kexec handoff test
scripts/test_bootstrap_l3.sh
# 5. run the custom bootstrap .img through the real fwupdate update flow (L2)
scripts/prepare_update_sysroot.sh   # once
python3 sim/tools/l2bootstrap.py
```

Generated outputs go to `out/bootstrap/` (gitignored):

- `bzImage` — `CONFIG_KEXEC=y`, USB EHCI/UHCI/Etron, usb-storage/UAS,
  ext4/vfat, SCSI disk, **recovery-probe extensions** (see below), no
  embedded initramfs, `-mno-movbe` for CE5315/QEMU-compatibility.
  Size after the recovery extensions: 1.9 MB (the flash kernel slot from the
  serial log is 0x27c730 ≈ 2.48 MB, so it still fits).
- `initramfs.cpio.gz` — BusyBox + kexec + `bootstrap/init`.
- `bootstrap.img` — 3.6.0.RAAA ADM image with the bootstrap kernel/initramfs
  and the original `builtin.tgz`; sidecars use the correct **POSIX `cksum`**
  algorithm (`fwimg.posix_cksum`), not zlib CRC32.

## Modern-toolchain patches

`bootstrap/patches/asustor-kbl-modern-gcc.patch` contains the small fixes
needed to compile the 2012 tree with gcc 14 / binutils 2.44:

- `arch/x86/boot/Makefile`: add `-fno-pic -fno-pie` to the 16-bit setup code
  (modern GCC defaults to PIE; `.code16gcc` cannot assemble GOTOFF relocs).
- `arch/x86/boot/boot.h`: force segment-register operands to registers
  (`"r"` instead of `"rm"`); GCC 14 otherwise picks memory destinations that
  are illegal for `mov %reg,%fs/%gs`.
- `arch/x86/include/asm/atomic64_32.h`: indirect call via a register instead
  of the old `"i"` symbol constraint.
- `arch/x86/include/asm/percpu.h`: `percpu_read_stable` uses `"m"` instead of
  the old `"p" (&var)` constraint.
- `drivers/acpi/osl.c`: drop `__initdata` from `osi_setup_entries` to avoid a
  GCC 14 section-type conflict.

The build script also:
- copies `include/linux/compiler-gcc4.h` to `compiler-gcc14.h`;
- disables `CONFIG_DEBUG_BUGVERBOSE` (old `%c0` inline-asm constraint);
- enables `CONFIG_USB_UHCI_HCD` for QEMU testing (real hardware uses the
  Etron HCD driver already in `kbl_defconfig`);
- sets `CONFIG_INITRAMFS_SOURCE=""` (external initramfs) and
  `CONFIG_PHYSICAL_ALIGN=0x400000`;
- builds with `KCFLAGS="-mno-movbe -fno-pic -fno-pie -fcommon ..."`.

`bootstrap/patches/kbl-ce5300-ehci.patch` carries the CE5300/TDI EHCI fixes
(openHC 0014) into 3.4.26: skip the SBRN (`0x60`) and port-wake (`0x62`) PCI
config reads that shadow BAR3 on `192e:0101` rev >= 6, and make
`tdi_in_host_mode()` read host mode from `USBMODE_EX` (`has_usbmode_ex`) when
`CONFIG_GEN3_USB` enables `has_hostpc`. Without this the EHCI controllers
report `USB 0.0 started` and are not halted on shutdown/kexec. The build
script applies both patches automatically, and `test_bootstrap_l3.sh` /
`test_alpine_usb_qemu.sh` re-run the QEMU USB paths with it.

## Stage-1 dumpflash and shell modes (2026-12-30)

`bootstrap/init` now supports extra kernel-cmdline modes (default behaviour
unchanged, `bootstrap=kexec`):

| Mode / options | Effect |
|---|---|
| `bootstrap=shell` | interactive BusyBox shell in stage-1 (inspect disks/MTD manually) |
| `bootstrap=dumpflash` | read-only dump of the largest `/dev/mtd*` (the 16 MB SPI NOR) |
| `dumpmode=serial` (default) | `base64(gzip(/dev/mtd0))` between `___DUMP_BEGIN___`/`___DUMP_END___` markers (decodable by `sim/tools/parse_serial_dump.py`) |
| `dumpmode=file` / `both` | raw `.bin` + `.sha256` written to a **separate rw USB device** selected by `dumpdev=/dev/sdX`, `dumpuuid=` or `dumplabel=` (default label `DUMPUSB`; the boot partition is never written) |
| `dumpafter=poweroff` (default) / `shell` / `kexec` | what happens after the dump |

QEMU test (`scripts/test_bootstrap_dump.sh`) — **PASS**: dumpflash mode
reports "no SPI-NOR MTD device found" in QEMU and does **not** kexec; shell
mode starts the interactive shell. The real dump path (markers + base64
payload) requires the CE5300 flash controller and is only validated on
hardware. Default kexec behaviour re-validated: `test_bootstrap_l3.sh`
**PASS**, `test_alpine_usb_qemu.sh` **PASS**.

Example (real hardware, later phase): boot USB with a second stick labeled
`DUMPUSB` and append
`bootlabel=BOOTUSB bootstrap=dumpflash dumpmode=both dumpafter=shell`.

## Recovery-probe kernel support (2026-12-30)

`bootstrap/kbl_recovery.config` is appended to `kbl_defconfig` by the build
script. It is based on the **official** ASUSTOR `linux-3.4.26-i386.config`
from the GPL sources (`asgpl`, ADM3.0.0 — see `docs/PRIOR-ART.md`), which
enables these on the shipping kernel:

- **SPI-NOR + MTD**: `SPI_CE5XX_SPI_FLASH` (`ce5xx-spi-flash`, the driver
  binding the S25FL129P1 seen in the boot log), `MTD_M25P80` + `MTD_CHAR`/
  `BLKDEVS`/`BLOCK` — the stage-1 kernel can expose `/dev/mtd*` for a
  full read-only 16 MB dump **before** kexec (the flash-dump gate in
  `docs/serial-console/NEXT-STEPS.md`).
- **SATA/AHCI + SCSI disk** (`SATA_AHCI`, `SCSI`, `BLK_DEV_SD`).
- **MD/RAID personalities** (linear/0/1/10/456, `MD_AUTODETECT`) so stage-1
  can inspect the internal ADM arrays read-only.
- **ext4 attributes** (`EXT4_FS_XATTR/POSIX_ACL/SECURITY`) and
  `USB_ETRON_UAS` (built-in, matching the official config's module choice).

QEMU note: QEMU has no CE5300 SPI-flash controller, so `/dev/mtd*` only
appears on real hardware; the AHCI/MD/ext4/UAS additions are exercised by
the normal QEMU USB scan/kexec tests. Re-validated after the change:
`test_bootstrap_l3.sh` PASS and `test_alpine_usb_qemu.sh` PASS (the full
bootstrap -> kexec -> Alpine -> SSH chain).

## Validation results (offline)

### L3 QEMU test — PASS

`scripts/test_bootstrap_l3.sh` boots the built stage-1 kernel with the
external initramfs, attaches a 64 MB ext4 `BOOTUSB` disk via QEMU USB storage
containing the official ADM 3.4.26 `bzImage` as stage 2 and a tiny stage-2
initramfs that prints a marker:

```
AS-202TE kexec USB bootstrap init, PID:1
  boot files found on /dev/sda
  cmdline: console=ttyS0,115200 kexec-stage2=OK
  kexec load ok, starting kernel
[    0.000000] Kernel command line: console=ttyS0,115200 kexec-stage2=OK
=== KEXEC STAGE 2 OK ===
console=ttyS0,115200 kexec-stage2=OK
```

Result: **PASS** (USB enumeration, ext4 mount, cmdline/initrd handoff, kexec
load and jump into the stage-2 kernel all verified in QEMU i386).

### L2 custom `.img` update flow — PASS

`sim/tools/l2bootstrap.py` copies `out/bootstrap/bootstrap.img` into the
sandbox and runs the real `fwupdate fwupdate` flow against the fake 16 MB MTD:

```
fwupdate exit: 0
MFH kernel: 0x170aae 0x1ad790 ramdisk: 0x31e23e 0x102567
autoscript: spi_flash rd 0x00170aae 0x00200000 0x001ad790 |
            spi_flash rd 0x0031e23e 0x02000000 0x00102567 | bootflash
sysparam: [0x200000, 0x1ad790, 0x2000000, 0x102567,
           0xba376218, 0x2776e092, 0x61a19685]
RESULT: PASS
```

The real updater wrote the new kernel/initramfs at the expected offsets,
generated a new RedBoot autoscript from the new MFH entries, and wrote the new
sizes/POSIX checksums into the bootprop/sysparam block.

### L2 over the verified factory flash — PASS (2026-12-31)

`l2bootstrap.py` now supports `SIM_FLASH_BASE` (same hook as `l2update.py`):
seeding the fake MTD with the verified factory dump
(`local-runs/mtd0.bin`, gitignored) runs the real `fwupdate fwupdate` flow
with the custom bootstrap `.img` **on top of the real factory layout**
(`docs/serial-console/captures/21_flash-layout-verified.md`).

Result (log: `docs/serial-console/captures/24_l2bootstrap-factory-flash-PASS.log`):

```
fwupdate exit: 0
MFH kernel: 0x170aae 0x1d2e00 ramdisk: 0x3438ae 0x102ab1
autoscript at 0x80800: spi_flash rd 0x00170aae 0x00200000 0x001d2e00 |
            spi_flash rd 0x003438ae 0x02000000 0x00102ab1 | bootflash
sysparam: [0x200000, 0x1d2e00, 0x2000000, 0x102ab1,
           0xd0e074eb, 0xcf8e8173, 0x61a19685]
CEFDK region 0x00000..0x80000 unchanged: OK
all changed bytes inside expected regions: OK
RESULT: PASS
```

Key findings over the factory base:

- the autoscript entry is reused **in place at `0x80800`** (not relocated to
  `0x170a04` like on the synthetic 0xFF base);
- **fwupdate DOES update the CEFDK-visible bootprop** when the kernel/
  initramfs geometry changes: `0x80188` kernel size, `0x801a4` initramfs
  flash offset, `0x801a8` initramfs size, plus the 32-byte blob at
  `0x801e0..0x80200`. (The earlier "bootprop untouched" conclusion was an
  artifact of the same-size official update; see
  `docs/serial-console/captures/21_flash-layout-verified.md`.)
- the CEFDK region stays byte-identical and all changed bytes fall inside
  the expected write regions.
- post-bootstrap flash saved to `local-runs/post-bootstrap-flash.bin`.

### L3 from the post-bootstrap flash payload — PASS

`scripts/test_bootstrap_l3_flash.sh` extracts the kernel/initramfs from the
post-bootstrap flash image through the MFH entries and boots **exactly those
payloads** in QEMU:

- `--stage2`: kexec handoff into the official ADM kernel — **PASS**
  (`captures/26_l3-post-bootstrap-flash-stage2-PASS.log`);
- full chain: bootstrap (flash payload) -> kexec -> Alpine 3.25.1 -> SSH —
  **PASS** (`captures/25_l3-post-bootstrap-flash-PASS.log`).

This closes the chain "real dump -> verified layout -> real fwupdate custom
update over the factory layout -> post-flash payload boots and kexecs into
Alpine" entirely offline. QEMU does not emulate CEFDK itself; validating the
CEFDK loader end-to-end remains a real-hardware step after a proven recovery
path.

### Full L3 Alpine Linux 3.25.1 x86 boot — PASS

`scripts/test_alpine_l3.sh` validates the complete offline chain in QEMU:

1. Stage-1 bootstrap scans the partitioned ext4 USB image (`BOOTUSB`) and
   finds `/dev/sda1`.
2. `kexec` loads Alpine **3.25.1 x86** kernel `7.3.9-0-lts` and
   `initramfs-lts`.
3. Alpine initramfs mounts the ext4 root partition (`root=/dev/sda1`) and
   switches root into the Alpine 3.25.1 minirootfs.
4. A test `inittab` runs `/l3-marker.sh` on `ttyS0`, prints the release and
   `uname`, and powers off.

Result (QEMU i386, EHCI USB, ~25 s wall time):

```
AS-202TE kexec USB bootstrap init, PID:1
  boot files found on /dev/sda1
  kexec load ok, starting kernel
[    0.000000] Linux version 7.3.9-0-lts (buildozer@build-3-25-x86) ...
[    2.320943] Alpine Init 3.15.0-r0
Alpine Init 3.15.0-r0
[    5.486430] Mounting root: ok.
=== ALPINE L3 USERSHELL OK ===
ALPINE_RELEASE=3.25.1
RESULT: PASS (bootstrap -> Alpine 3.25.1 x86 userspace)
```

Note: the Alpine `initramfs-lts` from the netboot directory does not include
`sd_mod`/`ext4` modules (they live in `modloop-lts`). The test script extracts
`sd_mod.ko`, `ext4.ko`, `jbd2.ko`, `mbcache.ko`, `crc16.ko` from
`modloop-lts`, adds them to the test initramfs and runs `depmod`. A normal
Alpine disk/USB installation uses `mkinitfs`/`modloop` to provide the same
modules. Alpine binaries are downloaded to `out/alpine/` (gitignored) and are
not committed.

Run it with:

```bash
scripts/install_qemu_system.sh
ALPINE_DIR=/path/to/cache scripts/test_alpine_l3.sh
# or omit ALPINE_DIR to download Alpine 3.25.1 assets into out/alpine
```

## Validation Alpine USB image for QEMU

`scripts/build_alpine_usb.sh` produces a 256 MB partitioned USB disk image
(MBR + one ext4 partition, label `ALPINEUSB`) in `out/alpine-usb/`:

- `alpine-usb.img` (plus `.sha256`, `README.txt`, `root-uuid.txt`,
  `id_ed25519_test` / `.pub`)
- Alpine 3.25.1 x86 rootfs (minirootfs) with **OpenRC**, **OpenSSH** and
  **mdadm** installed; rootfs modules copied from the augmented initramfs
  (USB EHCI/UHCI/xHCI, usb-storage/UAS, SCSI/sd_mod, SATA AHCI/libata,
  RAID0/1/10/456 + async/RAID6 deps, ext4/jbd2/mbcache, btrfs/libblake2b,
  e1000/e1000e/realtek PHY, vfat, msr/coretemp, lm63/rtc-ds1307/i2c-dev/
  regmap-i2c, etc. — see `docs/ADM-REVERSE-ENGINEERING.md` for why the
  hardware modules are included)
- `/boot/bzImage` = Alpine `vmlinuz-lts` 7.3.9-0-lts
- `/boot/ramdisk` = Alpine `initramfs-lts` with sd_mod/ext4/jbd2/mbcache/crc16
  injected from `modloop-lts`
- `/boot/cmdline` = `console=ttyS0,115200 root=UUID=... rw rootfstype=ext4 modules=sd-mod,usb-storage,ext4`
- OpenRC runlevels configured; serial getty on `ttyS0`; bench login
  **root / root** (change before real use)
- `networking` enabled in boot runlevel (DHCP on eth0 via ifupdown-ng/udhcpc)
- `sshd` enabled in default runlevel, with bench root password and generated
  test key `out/alpine-usb/id_ed25519_test` authorized in
  `/root/.ssh/authorized_keys`
- ext4 file ownership normalized to `root:root` via fakeroot (needed for sshd
  `/var/empty` privilege-separation checks)

Build and boot interactively in QEMU:

```bash
# assets are downloaded/cached in out/alpine if missing
scripts/build_alpine_usb.sh

# interactive serial console
scripts/run_alpine_usb_qemu.sh
# login: root / root ; exit QEMU: Ctrl+A then X

# QEMU user networking + SSH port forward
QEMU_NIC='user,model=e1000,hostfwd=tcp:127.0.0.1:2222-:22' \
    scripts/run_alpine_usb_qemu.sh
# from another terminal:
ssh -i out/alpine-usb/id_ed25519_test -p 2222 \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    root@127.0.0.1

# automated QEMU validation (boots, waits for SSH, checks release/network)
scripts/test_alpine_usb_qemu.sh
```

Validated with the same QEMU chain (stage-1 bootstrap -> kexec -> Alpine
3.25.1 x86 -> OpenRC -> serial login):

```
OpenRC 0.64.3 is starting up Linux 7.3.9-0-lts (i686)
...
Welcome to Alpine Linux 3.25
Kernel 7.3.9-0-lts on i686 (/dev/ttyS0)
as202te login: root
Password:
as202te:~# id
uid=0(root) gid=0(root) groups=0(root),...
as202te:~# cat /etc/alpine-release
3.25.1
as202te:~# uname -a
Linux as202te 7.3.9-0-lts #1-Alpine SMP PREEMPT_DYNAMIC ... i686 Linux
```

Networking + SSH validation in QEMU (with `QEMU_NIC=user,model=e1000,...`):

```
 * Starting networking ... *   eth0 ...udhcpc: lease of 10.0.2.15 obtained
 * Starting sshd ... [ ok ]
...
SSH_OK
uid=0(root) gid=0(root) groups=0(root),...
Linux as202te 7.3.9-0-lts #1-Alpine SMP PREEMPT_DYNAMIC ... i686 Linux
3.25.1
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> ... state UP
    inet 10.0.2.15/24 scope global eth0
```

Current image hash (rebuilt on every `build_alpine_usb.sh` run; root UUID
changes each build): `549df0270aeebb632498897edcfe393668b3fa0c7afbe2d16fb6854e542b2daf` (root UUID `4af2c963-e2ec-46ca-b721-61533d7c87cf` at build time).

This is a **QEMU validation image**, not yet a real-hardware-tested system.
The default build uses bench credentials for the automated tests; for a
real-device image build with production credentials:

```bash
BENCH_MODE=0 SSH_PUBKEY=/path/to/id_ed25519.pub scripts/build_alpine_usb.sh
# (optionally also ROOT_PW_HASH=<openssl passwd -6 hash> for serial login)
```

`BENCH_MODE=0` locks the root password (or uses `ROOT_PW_HASH`), sets
`PasswordAuthentication no` / `PermitRootLogin prohibit-password` and
authorizes only the key given by `SSH_PUBKEY`. AS-202TE-specific hardware
drivers (Etron USB, e1000 GBE, SATA AHCI, fan/LEDs) still need validation on
the board. The full module set from
`modloop-lts` is not embedded; only the initramfs module tree is copied into
the rootfs.

## Known notes / limitations

- The rebuilt 3.4.26 bootstrap kernel works when loaded directly by QEMU and
  as stage 1 of kexec; using the **rebuilt 3.4.26 kernel itself as the kexec
  stage-2 target** hangs in QEMU right after `Booting the kernel.` while the
  official ADM kernel works. The target stage 2 is a modern Alpine kernel, so
  this does not block the bootstrap path, but keep it in mind if debugging
  kexec target loaders.
- Real-hardware USB/CEFDK boot has not been tested yet; the full SPI flash dump
  and recovery path are still prerequisites before writing the flash.
