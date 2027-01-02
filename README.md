# ASUSTOR AS-202TE — reverse engineering & pre-flash simulator

Research workspace for reviving an ASUSTOR AS-202TE (Intel Atom CE5315
"Evansport", 1 GB RAM, 16 MB SPI boot flash, ADM 3.5.9.RWM1, EOL since
2022-09-01) with a modern, maintained Linux (target: Alpine Linux x86 on USB).

**Nothing in this repository writes to a real device.** The simulator is for
validating custom firmware images and boot ideas offline before touching the
NAS flash.

## Motivation

I bought my ASUSTOR AS-202TE back in 2013. It has worked perfectly ever since,
and I do not want to throw away hardware that is still completely functional.
The problem is that ASUSTOR stopped updating it: ADM 3.5.9.RWM1 is the last
official build for the AS-20/30/60 series (the ADM 3.5 line reached end of life
on 2022-09-01). It ships a Linux 3.4.26 kernel with glibc 2.22, OpenSSL 1.0.2n,
PHP 5.6.30, Samba 4.4.3, OpenSSH 7.9p1, BusyBox 1.19.3 and lighttpd 1.4.29 —
all EOL and unpatched.

I am not comfortable leaving a NAS permanently connected to my network while
it runs an unsupported OS with outdated services. That is why I started this
project: I want to keep using the hardware I already own, but run a modern,
maintained Linux system instead (target: Alpine Linux x86 booting from USB),
while preserving the internal ADM install and data disks.

The goal of this project is to run an updated Linux firmware version on my
ASUSTOR. I could not find anyone who had already done this with a model as old
as mine, so I decided to try it myself. What do I have to lose?

## Repository layout

- `docs/INSTALL.md` — end-to-end installation guide (build artifacts,
  prepare the USB stick, install the bootstrap on the AS-202TE, first-boot
  checks, rollback).
- `docs/DESIGN.md` — 3-layer simulator architecture (L1 formats, L2 real
  fwupdate validation, L3 QEMU full-system boot).
- `docs/L2.md` — deep RE notes: official `.img` format, embedded MD5 rule,
  accurate raw MFH format/entries/signatures, reconstructed flash layout,
  real update-flow logging, `l2update.py` result.
- `docs/STATUS.md` — current status / open items.
- `docs/RESEARCH-NOTES.md` — comparative analysis of external sources
  (rgsilva.com parts 1/2, openHC, mologie, asustor-kbl, hardware).
- `docs/PRIOR-ART.md` — survey of prior ASUSTOR NAS reverse engineering
  (mologie, liwei/*, openHC, mafredri/*, rgsilva, ruza.eu).
- `docs/MODIFIED-FIRMWARE-PLAN.md` — analysis of external boot (kexec/USB) and
  boot-time HDMI, updated with the decoded flash layout and safety gates.
- `docs/BOOTSTRAP.md` — USB kexec bootstrap (patched Linux 3.4.26 stage 1 +
  external initramfs), QEMU L3 test and custom `.img` L2 update-flow result.
- `docs/HARDWARE-AS-202TE.md` — board photos/connector notes and serial
  header observations.
- `docs/board-pinout.svg` — photo-matched schematic board pin/connector map
  (serial header, fan candidate, unidentified header cluster, long slot,
  bottom-edge I/O; not to scale).
- `docs/RECOVERY-RUNBOOK.md` — SPI-NOR recovery runbook built from the
  verified dump (CEFDK shell commands + external programmer option); the gate
  before any real flash write.
- `docs/KERNEL-CONFIG-CHECKLIST.md` — bootstrap/modern-kernel config
  checklist derived from the official ASUSTOR `linux-3.4.26-i386.config`
  (`asgpl`): what stage-1 carries, what Alpine provides, what still needs
  porting (I2C/GPIO/SPI/LEDs).
- `docs/ADM-REVERSE-ENGINEERING.md` — ADM 3.5.9 reverse-engineering map:
  boot/service graph, hardware controllers (SATA/e1000/USB/SPI/I2C/GPIO/
  fan/LED/buzzer), storage/volumes/shared memory, web/auth, update/recovery
  and Alpine driver gap analysis.
- `docs/serial-console/` - decoded serial console (`ttyS0`): **UART 115200 8N1,
  normal polarity**, full boot logs (CEFDK/BIOS v0.28, RedBoot 1.0023,
  Linux 3.4.26, ADM 3.5.9.RWM1, root console), methodology (`METHODOLOGY.md`),
  sanitized raw captures, and `NEXT-STEPS.md` for the read-only flash dump.
- `sim/tools/fwimg.py` — parse/verify/build/sidecar for ASUSTOR ADM `.img`.
- `sim/tools/mfhtool.py` — raw CEFDK Master Flash Header parser/builder/
  verifier/re-signer (4 copies at flash 0x80000, 0x14 header, 32-byte entries,
  SHA-256 per copy, no RSA).
- `sim/tools/l2test.py` — runs the **real** `/usr/sbin/fwupdate` (i386, from
  ADM 3.5.9.RWM1) under qemu-i386 against synthetic images and checks exit
  codes.
- `sim/tools/l2update.py` — runs the **real full `fwupdate fwupdate` flow** on
  a fake 16 MB MTD (kernel/ramdisk/autoscript/sysparam/MFH writes) and
  verifies the result against the serial boot-log offsets.
- `sim/tools/sandbox.sh` — isolated proot + qemu-i386 runner with a private
  tmpfs `/dev/shm` (see docs/L2.md).
- `sim/tools/l2bootstrap.py` — runs the real `fwupdate` update flow on the
  custom bootstrap `.img` and verifies new MFH entries, autoscript, sysparam
  checksums and payloads.
- `sim/tools/parse_serial_dump.py` — reconstructs a flash dump from an
  inverted-console log containing a `___DUMP_BEGIN___` / `___DUMP_END___`
  base64+gzip payload (offline helper, no hardware access).
- `sim/mtdmock/fakemtd.c` — freestanding i386 `LD_PRELOAD` shim for
  `MEMGETINFO`/`MEMERASE` on top of a regular fake flash file.
- `scripts/inverted-uart.ps1` — Windows PowerShell tool to capture/send on the
  console via FT232 bit-bang (800 kbaud, software 8N1 decode/encode, auto
  polarity detection for the normal/inverted header connection points).
- `scripts/install_tooling.sh` — fetches `qemu-user` + `proot` into
  `sim/tools/` without root.
- `scripts/prepare_sysroot.sh` — rebuilds `sim/sysroot` from the official
  `X86_3.5.9.RWM1.img`.
- `scripts/prepare_update_sysroot.sh` — creates `sim/sysroot_update` for
  `fwupdate fwupdate` flow tests.
- `scripts/build_mtdmock.sh` — builds `sim/mtdmock/libfakemtd.so`.
- `bootstrap/init` — USB-by-UUID/label kexec init script for the external
  bootstrap initramfs; `bootstrap/patches/` has the modern-gcc patch set and
  the CE5300 EHCI quirk patch for stage-1.
- `scripts/build_bootstrap.sh` — builds the patched i386 bootstrap `bzImage`
  and external `initramfs.cpio.gz` (from `asustor-kbl`), applying
  `bootstrap/kbl_recovery.config` (SPI-NOR/MTD, AHCI, MD/RAID, ext4 attrs)
  so stage-1 can dump flash/inspect disks before kexec.
- `scripts/build_bootstrap_img.sh` — packages `out/bootstrap/bootstrap.img`
  (3.6.0.RAAA custom ADM image with original `builtin.tgz`).
- `scripts/install_qemu_system.sh` — fetches `qemu-system-i386` + deps into
  `sim/tools/qsys` without root.
- `scripts/test_bootstrap_l3.sh` — QEMU L3 test: USB ext4 scan + kexec into a
  stage-2 kernel.
- `scripts/test_alpine_l3.sh` — full QEMU L3 test: bootstrap -> kexec ->
  Alpine Linux 3.25.1 x86 kernel/initramfs -> ext4 rootfs -> userspace on
  ttyS0.
- `scripts/build_ce_drivers.sh` — builds the out-of-tree CE5315 modules
  (I2C, GPIO, watchdog, SPI-flash, PWM) and the CE5300-patched
  `ehci-hcd`/`ehci-pci` pair against the Alpine `7.3.11-0-lts` headers;
  `--test` also runs the QEMU load/unload test.
- `scripts/build_alpine_usb.sh` — builds a 256 MB validation USB image;
  `CE_MODULES=1` builds the hardware variant (repo kernel `7.3.11-0-lts`,
  CE modules + CE5300-patched EHCI modules, LM63/DS1307 bring-up services,
  fan-control loop) for the real AS-202TE.
  (`out/alpine-usb/alpine-usb.img`) with Alpine 3.25.1 x86 + OpenRC + serial
  getty + DHCP networking + SSH server (bench root/root and test key), plus
  storage/RAID/filesystem and AS-202TE hardware-monitor/RTC modules, usable
  through the bootstrap in QEMU.
- `scripts/run_alpine_usb_qemu.sh` — interactive QEMU runner for that image
  (bootstrap -> kexec -> Alpine login on ttyS0; set `QEMU_NIC` for networking
  and SSH port forwarding).
- `scripts/test_alpine_usb_qemu.sh` — automated QEMU validation of the
  Alpine USB image (bootstrap -> kexec -> OpenRC -> DHCP -> SSH login).
- `scripts/run_adm_web.sh` — runs the real ADM web stack (lighttpd 1.4.29 +
  webman CGIs) inside the L2 sandbox; `http://127.0.0.1:8000/` in a browser
  shows the genuine first-boot setup wizard (`ADM_WEB_PORT=` to change,
  `ADM_WEB_PORTAL=1` to also bind `/usr/builtin`).
- `scripts/test_adm_web_qemu.sh` — automated check of that stack.
- `drivers-ce/` — GPL kernel drivers for the AS-202TE hardware (I2C, GPIO,
  SPI flash, watchdog) from the official ASUSTOR GPL drop, plus the
  openHC-derived `pwm-ce5300` driver and CE5300 EHCI patches; see
  `docs/ALPINE-HW-PORT.md` and `drivers-ce/README.md`.
- `scripts/test_bootstrap_dump.sh` — QEMU test of the stage-1
  `bootstrap=dumpflash` / `bootstrap=shell` modes (no MTD in QEMU; real dump
  path validated on hardware later).
- `sim/seed/shm/` — synthetic `.nas.summary/.nas.diskstat/.nas.partstat`,
  `/HALINFO` and semaphore mocks.

## Quick start (L2)

```bash
# 1. get tooling (network + Debian apt sources; no sudo)
scripts/install_tooling.sh
# 2. download the official AS-202TE image (X86, NOT X64_G1 which is as-6xx)
curl -LO https://downloadgb.asustor.com/download/adm/X86_3.5.9.RWM1.img
sha256sum X86_3.5.9.RWM1.img   # 5d8ccdb96baa840f906cb849675a8850aa9a6925d2628007cf134499108069e1
# 3. extract initramfs and build the mocked sysroot
scripts/prepare_sysroot.sh X86_3.5.9.RWM1.img
# 4. run the L2 check_fw_valid matrix against the real fwupdate
python3 sim/tools/l2test.py
# 5. run the real full fwupdate update flow on a fake 16 MB flash
scripts/prepare_update_sysroot.sh
python3 sim/tools/l2update.py
# 6. MFH raw format self-test
python3 sim/tools/mfhtool.py selftest
# 7. L3 bootstrap build + QEMU kexec test (needs asustor-kbl checkout)
KBL_SRC=/path/to/asustor-kbl scripts/build_bootstrap.sh out/bootstrap
scripts/install_qemu_system.sh
scripts/test_bootstrap_l3.sh
# 8. custom bootstrap .img accepted/written by the real fwupdate flow
scripts/build_bootstrap_img.sh
python3 sim/tools/l2bootstrap.py
# 9. full L3 chain: bootstrap -> kexec -> Alpine 3.25.1 x86 userspace in QEMU
scripts/test_alpine_l3.sh
# 10. validation Alpine USB image + interactive QEMU boot (root/root)
scripts/build_alpine_usb.sh
# production variant (root password locked, key-only SSH):
#   BENCH_MODE=0 SSH_PUBKEY=/path/to/id_ed25519.pub scripts/build_alpine_usb.sh
scripts/run_alpine_usb_qemu.sh
scripts/test_alpine_usb_qemu.sh   # automated SSH/DHCP validation
```

Expected: `l2test.py` -> `RESULT: ALL PASS`; `l2update.py` -> `RESULT: PASS`;
`mfhtool.py selftest` -> `selftest: PASS`; `test_bootstrap_l3.sh` ->
`RESULT: PASS`; `l2bootstrap.py` -> `RESULT: PASS`; `test_alpine_l3.sh` ->
`RESULT: PASS` (Alpine 3.25.1 x86 userspace).

## Prebuilt binaries (CI artifacts)

Every push to `main` builds the runnable outputs and publishes them as
GitHub Actions artifacts (expire after the default 90 days; rebuilt on
each push). Nothing is committed to git:

| artifact | contents |
|---|---|
| `ce-drivers` | `out/ce-drivers/*.ko` (production modules: `i2c-pxa`, `i2c-pxa-pci`, `intelce_gpio`, `intelce_wdt`, `ce5xx_sflash`, `pwm-ce5300`), `out/ce-drivers-test/*.ko` (QEMU-bind test variants with `CE_QEMU_TEST` PCI IDs) and `out/ce-ehci/*.ko` (CE5300-patched `ehci-hcd`/`ehci-pci`, deployed as a pair) |
| `buzzctrl` | `buzzctrl` - static i386 binary (PC-speaker buzzer tool) |
| `alpine-usb-ce` | `alpine-usb.img` (256 MB, CE modules + buzzctrl embedded), `.sha256`, `kernel-version.txt`, `README.txt` |

Download with the GitHub CLI (last successful run of the workflow):

```bash
cd asustor-as-202te-sim
RUN=$(gh run list --repo orih-labs/asustor-as-202te-sim --workflow ci.yml \
    --branch main --status success --limit 1 --json databaseId -q '.[0].databaseId')
gh run download "$RUN" --repo orih-labs/asustor-as-202te-sim -D /tmp/artifacts
# or a single artifact:
gh run download "$RUN" --repo orih-labs/asustor-as-202te-sim -n alpine-usb-ce -D /tmp/artifacts
```

Then use them directly:

```bash
# CE kernel modules (load on the AS-202TE / in QEMU test kernels):
sudo insmod /tmp/artifacts/ce-drivers/ce-drivers/i2c-pxa.ko
# buzzctrl:
sudo cp /tmp/artifacts/buzzctrl/buzzctrl /usr/sbin/buzzctrl
# Alpine USB image (write to USB, or boot in QEMU):
cd /tmp/artifacts/alpine-usb-ce && sha256sum -c alpine-usb.img.sha256
```
(With a single `-n <artifact>` download the files land directly in the
target directory, without the artifact-name subdirectory.)

Rebuild locally instead: `scripts/build_ce_drivers.sh [--test]`,
`scripts/build_buzzctrl.sh`, `CE_MODULES=1 scripts/build_alpine_usb.sh`.

### QEMU tests in CI

The `qemu-tests` job builds the stage-1 bootstrap kernel/initramfs (plus the
CE modules, buzzctrl and the CE Alpine USB image) and runs real QEMU boots
with output assertions:

- `scripts/test_bootstrap_dump.sh` - `bootstrap=dumpflash` and
  `bootstrap=shell` modes (stage-1 must not kexec).
- `scripts/test_alpine_l3.sh` - bootstrap -> kexec -> Alpine 3.25.1 x86
  userspace marker.
- `scripts/test_alpine_usb_qemu.sh` - full CE USB image: OpenRC -> DHCP ->
  SSH login as root; checks release, kernel, network and that the CE i2c
  modules, `pwm-ce5300` and patched out-of-tree EHCI modules loaded.
- `python3 sim/board_sim.py all --synthetic` - the complete flash procedure
  against a **generated** factory-like baseline flash (no flash dump): real
  `fwupdate` update with `bootstrap.img`, boot from the updated autoscript
  into the Alpine USB image (kexec + SSH), rollback of the baseline regions,
  and boot of the restored baseline kernel (marker initramfs).
- in the `ce-drivers` job: `scripts/test_ce_bind_qemu.sh` - the
  `CE_QEMU_TEST` modules bind to QEMU PCI devices, exercise GPIO MMIO via
  sysfs and register the PWM pwmchip; `scripts/test_ce_drivers_qemu.sh` for
  module load/unload; and `scripts/test_ce_ehci_qemu.sh` for the patched
  `ehci-hcd`/`ehci-pci` pair with QEMU `-device usb-ehci` (asserts
  `USB 2.0 started`, not `USB 0.0`).

The CI downloads the public official `X86_3.5.9.RWM1.img` (sha256 pinned)
for the real `fwupdate` sysroot and `builtin.tgz` - no extracted vendor
files are committed. `sim/board_sim.py all` (factory-dump baseline) and
`sim/cefdk-harness/run_harness.sh` (real CEFDK shell handler in QEMU) still
need the verified device dump (`local-runs/mtd0.bin`, gitignored); run those
locally.

## Key findings

- Correct image for AS-202TE is `X86_3.5.9.RWM1.img` (architecture=x86,
  support_models=as-2xx as-3xx). `X64_G1_3.5.9.RWM1.img` is for AS-6xx/x86_64.
- The ADM `.img` header is 20 lines (`kernel_skip=21` -> `tail -n +21`), then a
  tar with `initramfs`, `builtin.tgz`, `bzImage` and `.cksum`/`.md5sum` sidecars.
- Embedded image MD5 rule: MD5 of the whole file after replacing the 32 hex
  chars after `md5sum=` with `md5("ASUSTOR" + 9 NULs)`
  (`9e43e45f1befa4851add69ce458f9290`).
- Raw MFH at flash `0x80000`: 4 x 0x200 copies, 0x14-byte header per copy
  (present=1, next-copy pointer, entry count, boot-list count), 32-byte entries
  `{type,id,flags,offset,size,label[12]}`, SHA-256 at `+0x1e0` per copy, no RSA.
- Reconstructed flash layout from the serial boot log:
  `bl_params` `0xb15f0` (0x80000), script `0x170a04` (0xaa), kernel `0x170aae`
  (0x27c730), ramdisk `0x3ed1de` (0xc12278).
- Real `fwupdate` update flow reproduces these exact offsets and writes valid
  MFH/autoscript/sysparam/kernel/ramdisk into the fake flash (`l2update.py`).
- USB kexec bootstrap (Linux 3.4.26 `asustor-kbl` patched for gcc 14 + CE5300
  EHCI quirks) builds, scans an ext4 USB boot partition by label/UUID, kexecs
  into a stage-2 kernel in QEMU (`test_bootstrap_l3.sh` PASS), and its custom
  `.img` is accepted and written by real `fwupdate` (`l2bootstrap.py` PASS).
  The full QEMU chain now reaches **Alpine Linux 3.25.1 x86 userspace** on
  ttyS0 (`test_alpine_l3.sh` PASS). See `docs/BOOTSTRAP.md`.
- CE5300 PWM controller (`8086:089f`, 4 channels, 27 MHz tick) is exposed via
  the openHC-derived `pwm-ce5300` port; loaded read-only in the CE image
  because the AS-202TE fan channel mapping is unverified (LM63 remains the
  primary fan path). The three CE5300 EHCI controllers need openHC's 0014
  fixes (skip SBRN/port-wake config reads that shadow BAR3; `has_hostpc` +
  `has_usbmode_ex`); the CE image ships patched `ehci-hcd`/`ehci-pci` modules
  and stage-1 carries the same patch, both QEMU-validated.
- Serial console is **inverted TTL UART 115200 8N1** (idle low, start bit
  high); FT232 hardware UART shows garbage, but D2XX bit-bang at 800 kbaud with
  software decode recovers the full boot log.
- Internal flash holds CEFDK/RedBoot + MFH + kernel + initramfs (mini-OS);
  full ADM rootfs (`builtin.tgz`) lives on the first disk partition. `libmfh`
  writes SPI flash via `Mfh_Write_MTD`.
- ADM storage uses standard mdadm RAID arrays (`/dev/md0` system volume at
  `/volume0`, `/dev/mdN` data volumes at `/volumeN`) and ext4/btrfs; ADM's
  disk/volume layer calls standard `mdadm`, `sgdisk`/`parted` and `mkfs`
  tools. Data disks can be assembled/read from Alpine with standard tools
  (confirmed read-only on real disks still pending).
- Hardware map from ADM RE: CE5310 (CE5300 family), AHCI SATA, Intel
  `8086:2e6e` GBE driven by mainline-class `e1000`, CE5300 EHCI + Etron
  `1b6f:7023/7052` xHCI, S25FL129P1 16 MiB SPI NOR (`ce5xx-spi-flash`),
  4x PXA I2C (`8086:2e68`) with DS1307 RTC (bus 3, `0x68`) and LM63 fan
  controller (bus 2, `0x4c`), CE5300 GPIO `8086:2e67` (buttons GPIO 11/13/14,
  LEDs via `asleddrv`/`/proc/asled`), CPU temperature via MSR `0x19c`.
  See `docs/ADM-REVERSE-ENGINEERING.md`.

## License

Code and scripts in this repository are licensed under
**GPL-2.0-or-later** (see `LICENSE`; SPDX `GPL-2.0-or-later`). This choice
keeps the repo compatible with the GPL-2.0 kernel-derived material this
project builds on and may reuse or port:

- ASUSTOR official GPL kernel sources and configs (`asgpl`) mirrored by
  `liwei/asustor-linux-3.4.26` / `liwei/asustor-kbl` (Linux GPL-2.0 tree);
- `mafredri/asustor-platform-driver` (GPL-2.0-or-later kernel modules);
- openHC / `powervr_sgx` (GPL-2.0 kernel code + MIT userland);
- Thecus N2520 RE (`eagleusb/thecus-n2520`) GPL-2.0 driver/board material.

Full credit and reference list: `docs/PRIOR-ART.md`. No ASUSTOR-proprietary
firmware, binaries or extracted rootfs files are committed here.

## Hardware / safety notes

- Serial console: use 3.3 V FT232 (never connect adapter VCC), common GND,
  RX/TX crossed, series resistor recommended; board UART uses inverted
  polarity (see `docs/serial-console/`). Pinout of J1/headers has not been
  fully published; treat any write command in RedBoot/CEFDK as dangerous.
- The UART/CEFDK/RedBoot console is the recovery path, but **do not write to
  the flash before a full 16 MB dump and a verified recovery path**. Next step
  is a read-only dump from the ADM root shell (`docs/serial-console/NEXT-STEPS.md`).
- No vendor binaries, firmware images or extracted rootfs are committed here.
