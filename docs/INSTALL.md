# AS-202TE installation guide (Alpine Linux on USB via bootstrap kexec)

This is the end-to-end guide to running maintained Alpine Linux 3.25 (x86)
on an ASUSTOR AS-202TE, keeping the 16 MB SPI flash recovery intact.

**Read this first (status):** every step has been validated offline in QEMU
(`scripts/test_alpine_usb_qemu.sh`, `sim/board_sim.py all`,
`sim/cefdk-harness/run_harness.sh`), but the complete procedure has **not
yet been run on a physical AS-202TE**. The hard safety gate is:

> Never write the SPI flash without a verified full 16 MB dump
> (`md5 cd6b44232b43cbe78a68b49bb57b53ca`) stored off-device and a
> rehearsed recovery (`docs/RECOVERY-RUNBOOK.md`).

## How it works

```
SPI flash (16 MB)                          USB stick (label ALPINEUSB)
+--------------------------+               +-------------------------------+
| 0x000000 CEFDK + RedBoot |  (untouched)  | /boot/bzImage  Alpine 7.3.11  |
| 0x080000 MFH + autoscript|               | /boot/ramdisk  initramfs      |
| ... kernel slot          |  <-- updated  | /boot/cmdline  root=UUID=...  |
| ... ramdisk slot         |  by fwupdate  | /  ext4 rootfs (OpenRC, SSH,  |
+--------------------------+               |    CE modules, fan/RTC setup) |
                                           +-------------------------------+
Boot chain:
CEFDK -> autoscript loads kernel+initramfs from flash -> stage-1 Linux 3.4.26
  bootstrap initramfs scans USB -> kexec -> Alpine 3.25.1 x86 (7.3.11-0-lts)
```

- **Stage 1** (`out/bootstrap/bootstrap.img`): custom ADM 3.6.0.RAAA image
  carrying a patched Linux 3.4.26 i386 kernel (`CONFIG_KEXEC=y`, USB,
  ext4/vfat, SCSI/AHCI) plus a BusyBox+kexec initramfs. It is applied by the
  real ADM `fwupdate` flow; CEFDK/RedBoot (`0x000000..0x080000`) is never
  touched. The bootstrap scans USB partitions for `/boot/bzImage`,
  `/boot/ramdisk` and `/boot/cmdline` and kexecs into Alpine. If nothing is
  found it drops to a BusyBox shell on the serial console.
- **Stage 2** (`out/alpine-usb/alpine-usb.img`): 256 MB USB disk image with
  Alpine 3.25.1 x86 (kernel `7.3.11-0-lts`), OpenRC, DHCP networking, SSH,
  serial getty, plus the CE5315 drivers (`i2c-pxa`, `i2c-pxa-pci`,
  `intelce_gpio`, `intelce_wdt`, `ce5xx_sflash`), the LM63 fan-control /
  DS1307 RTC bring-up services and `buzzctrl`.
- **Recovery**: the verified full dump can always be written back via the
  CEFDK shell (`docs/RECOVERY-RUNBOOK.md`), or with an external SPI
  programmer.

The internal ADM install and your data disks are not modified by this
procedure (the USB image is the new root filesystem; SATA disks are left
as-is for you to mount).

## 1. Prerequisites

### Host machine

Linux (Debian/Ubuntu) or **WSL2** on Windows (Git Bash native is not
supported by the QEMU/image scripts). Install the tooling:

```bash
sudo apt-get update
sudo apt-get install -y \
    git curl python3 ca-certificates \
    gcc gcc-multilib libc6-dev-i386 make \
    bison flex bc libssl-dev libelf-dev \
    parted e2fsprogs kmod cpio gzip xz-utils openssl fakeroot \
    squashfs-tools
```

Get the repository and the project QEMU/tooling (no root needed for these
two):

```bash
git clone https://github.com/orih-labs/asustor-as-202te-sim.git
cd asustor-as-202te-sim
scripts/install_qemu_system.sh
scripts/install_tooling.sh
```

### Hardware

- ASUSTOR AS-202TE (CE5315).
- 3.3 V USB-UART adapter wired to the serial header (never connect adapter
  VCC; common GND; ~1 kΩ in series with adapter TXD). Console is
  **115200 8N1**.
- USB stick of at least 512 MB (all contents are erased).
- Wired LAN and, for recovery, a TFTP server reachable from the NAS.
- The verified 16 MB factory dump (`mtd0.bin`, md5
  `cd6b44232b43cbe78a68b49bb57b53ca`) stored off-device.

### Local files (gitignored)

```bash
# verified factory dump (source of the flash layout/RE blobs)
mkdir -p local-runs
cp /path/to/mtd0.bin local-runs/mtd0.bin
md5sum local-runs/mtd0.bin     # cd6b44232b43cbe78a68b49bb57b53ca

# official ADM 3.5.9.RWM1 image (needed for builtin.tgz in bootstrap.img)
curl -LO https://downloadgb.asustor.com/download/adm/X86_3.5.9.RWM1.img
sha256sum X86_3.5.9.RWM1.img   # 5d8ccdb96baa840f906cb849675a8850aa9a6925d2628007cf134499108069e1
scripts/prepare_sysroot.sh X86_3.5.9.RWM1.img   # creates extracted/
```

### Safety gate (mandatory before step 5)

1. `local-runs/mtd0.bin` exists, is 16 MiB and matches the md5 above.
2. Serial RX **and** TX are proven (see `docs/serial-console/NEXT-STEPS.md`).
3. Recovery is rehearsed / understood: `docs/RECOVERY-RUNBOOK.md` (CEFDK
   `tftp get` + `spi_flash wr` + `md5` read-back). You need to be able to
   enter the CEFDK shell (a key press at the boot prompt) and reach your
   TFTP server from the NAS.

## 2. Build the pieces

The CI also publishes prebuilt artifacts (see the "Prebuilt binaries"
section of `README.md`), but for a real installation you want the production
credentials build, so build locally:

```bash
# 1. CE kernel modules (7.3.11-0-lts) -> out/ce-drivers/*.ko
scripts/build_ce_drivers.sh

# 2. buzzer tool (static i386) -> out/buzzctrl/buzzctrl
scripts/build_buzzctrl.sh

# 3. Alpine USB image, hardware variant with production credentials.
#    Use your own SSH public key; keep it outside the repo or in local-runs/.
#    Optional: ROOT_PW_HASH="$(openssl passwd -6)" unlocks serial login.
CE_MODULES=1 BENCH_MODE=0 SSH_PUBKEY=/path/to/id_ed25519.pub \
    scripts/build_alpine_usb.sh
#    -> out/alpine-usb/alpine-usb.img (+ .sha256, README.txt, root-uuid.txt)
#    Bench/testing alternative (root/root on serial, no key required):
#    CE_MODULES=1 scripts/build_alpine_usb.sh

# 4. Stage-1 bootstrap kernel + initramfs + custom ADM image.
#    Clones liwei/asustor-kbl into third_party/ on first run.
scripts/build_bootstrap.sh
scripts/build_bootstrap_img.sh
#    -> out/bootstrap/bootstrap.img
```

Notes:

- `CE_MODULES=1` is required for the real board. Without it the image uses
  the pinned netboot kernel `7.3.9-0-lts`, which does not match the CE
  modules built for `7.3.11-0-lts`.
- The production image (`BENCH_MODE=0`) locks the root password, disables
  SSH password authentication and authorizes only your `SSH_PUBKEY`.
  `ROOT_PW_HASH` optionally enables serial console login.
- The CI artifact `alpine-usb-ce` is built with the default `BENCH_MODE=1`
  (root/root bench password) — fine for testing, not for a permanent
  install.

### Optional offline validation before touching the NAS

```bash
python3 sim/board_sim.py all          # update -> boot(alpine) -> rollback -> boot(factory)
scripts/test_alpine_usb_qemu.sh       # boots the CE image in QEMU via SSH
scripts/test_ce_drivers_qemu.sh       # module load/unload on Alpine 7.3.11
sim/cefdk-harness/run_harness.sh      # CEFDK shell handler in QEMU
```

All four end with `PASS`/`RESULT: PASS`. The GitHub Actions pipeline runs
the QEMU tests with output assertions: `test_ce_drivers_qemu.sh`,
`test_ce_bind_qemu.sh`, `test_bootstrap_dump.sh`, `test_alpine_l3.sh`,
`test_alpine_usb_qemu.sh` and `sim/board_sim.py all --synthetic` (a
generated factory-like baseline flash - no device dump needed). The
factory-dump baseline (`sim/board_sim.py all`) and `sim/cefdk-harness/
run_harness.sh` still run locally against your `local-runs/mtd0.bin`.

## 3. Write the USB stick

```bash
cd /path/to/asustor-as-202te-sim
cd out/alpine-usb && sha256sum -c alpine-usb.img.sha256 && cd -

lsblk                                 # identify the USB device, e.g. /dev/sdb
sudo dd if=out/alpine-usb/alpine-usb.img of=/dev/sdb bs=4M conv=fsync status=progress
sync
```

Replace `/dev/sdb` with the actual USB device (not a partition, not your
system disk). The image contains an MBR and one ext4 partition labeled
`ALPINEUSB` with `/boot/bzImage`, `/boot/ramdisk` and `/boot/cmdline`.

Optional check on the host:

```bash
sudo mount /dev/sdb1 /mnt
cat /mnt/boot/cmdline    # console=ttyS0,115200 root=UUID=... rw rootfstype=ext4 ...
ls /mnt/boot /mnt/etc/init.d/asustor-* /mnt/usr/sbin/buzzctrl
sudo umount /mnt
```

## 4. Install on the AS-202TE (stage 1 into flash)

Make sure the USB stick is inserted in the NAS and the serial console is
attached and logging.

1. Boot the NAS into **ADM 3.5.9** as usual.
2. Copy `out/bootstrap/bootstrap.img` to the NAS (e.g. via an SMB share or
   the ADM web file manager).
3. Apply it through ADM's **manual firmware update** (Settings / Update —
   the upload page that feeds `/usr/sbin/fwupdate`; exact menu wording
   varies slightly by ADM 3.5.9 build). Do **not** interrupt power during
   the update.
   - The image is version `3.6.0.RAAA` with `base_version=3.5.9.RWM1`, so
     ADM accepts it; the real `fwupdate` flow was validated offline over the
     verified factory flash (`captures/23`, `24`, `sim/board_sim.py`).
4. The NAS reboots automatically. On serial you should see the normal
   CEFDK/autoscript path, then the stage-1 kernel and:

   ```
   AS-202TE kexec USB bootstrap init, PID:1
     boot files found on /dev/sdX1
     kexec load ok, starting kernel
   ```

   followed by Alpine 3.25 booting. Wait times in QEMU are ~25 s; on the
   real Atom CE5315 allow a bit longer.

5. Log in:
   - Serial console: `root` + your `ROOT_PW_HASH` password (production) or
     `root`/`root` (bench build).
   - SSH: `ssh -i /path/to/id_ed25519 root@<nas-ip>` (production) or the
     bench key in `out/alpine-usb/id_ed25519_test` (bench build).

If the bootstrap finds no `/boot/bzImage` across the USB partitions it
opens a BusyBox shell on the serial console instead of booting. Check the
USB stick and its contents from there, then reboot.

**If anything goes wrong**, restore the factory flash from the verified
dump with the CEFDK shell as described in `docs/RECOVERY-RUNBOOK.md`
(`tftp get` the dump to `0x02000000`, `md5` check, `spi_flash wr`, read-back
`md5`). Do not try random recovery commands.

## 5. First boot checks

```bash
cat /etc/alpine-release        # 3.25.1
uname -a                       # ... 7.3.11-0-lts ... i686
ip addr                        # eth0 DHCP address
ip route
rc-service asustor-hwsetup status
rc-service asustor-fan status
dmesg | grep -iE 'lm63|rtc-ds1307|i2c-pxa|intelce_gpio|intelce_wdt|ce5xx|pwm|ehci|out-of-tree'
ls /sys/bus/i2c/devices/       # expect i2c-2 (lm63 0x4c) and i2c-3 (ds1307 0x68)
cat /sys/class/hwmon/hwmon*/fan1_input
cat /sys/class/hwmon/hwmon*/pwm1
ls /sys/class/pwm/             # pwm-chip for 8086:089f; read-only check, do not write yet
buzzctrl findme                # short beep (if you want to test the buzzer)
lsmod                          # i2c-pxa, i2c-pxa-pci, pwm-ce5300, lm63, rtc-ds1307, ...
```

The CE image replaces Alpine's stock `ehci-hcd`/`ehci-pci` modules with
CE5300-patched builds; their unsigned-signature note and the
`loading out-of-tree module taints kernel` message in `dmesg` are expected.
On the real EHCI controllers the patched driver should report `USB 2.0
started` (not `USB 0.0 started`); validate USB boot/kexec on hardware.

Hardware note: the fan-control loop (`/usr/sbin/asustor-fan.sh`, config
`/etc/asustor-fan.conf`) is conservative and fails safe to 100% PWM if the
LM63 reports 0 RPM while PWM > 0. Watch the first boot on the serial
console and confirm the fan actually responds before leaving the NAS
unattended. The CE image also loads `pwm-ce5300` (CE5300 PWM controller
`01:0b.6`) so its pwmchip is visible, but it never writes PWM channels
automatically: the AS-202TE fan channel mapping is unverified and the LM63
remains the primary fan path. Do not write `pwmchip*` until you have
confirmed the fan wiring/channel with thermal monitoring.

Optional pieces not installed by the image:

- LEDs: copy `tools/asled/asled-led.sh` (uses the ported `intelce_gpio`
  driver; map in `docs/ASLED-MAP.md`) and run it as needed.
- Watchdog: `modprobe intelce_wdt` -> `/dev/watchdog` (1..68 s, default
  Alpine watchdog tooling can use it).
- SPI flash from Linux: `modprobe ce5xx_sflash` -> SPI NOR under
  `/dev/mtd*` (CSR/PIO path only; do not experiment with erase/write).

Internal data disks (mdadm/ext4/btrfs/vfat) are detected by the kernel
modules included in the image; mount them with the usual Alpine tools
(`apk add mdadm e2fsprogs`, etc.) and keep ADM-style RAID metadata intact.

## 6. Rollback / uninstall

Because the stage-1 bootstrap overwrites the flash kernel/ramdisk slots
(leaving CEFDK/RedBoot untouched), getting the factory ADM back is a flash
restore, not just removing the USB stick:

1. **From the verified dump (recommended, rehearsed path):** power up,
   interrupt the boot at `Hit a key to start the shell...`, and follow
   `docs/RECOVERY-RUNBOOK.md` option A (TFTP the 16 MB `mtd0.bin` to
   `0x02000000`, verify `md5`, `spi_flash wr 0x0 0x02000000 0x01000000`,
   read back and verify `md5`, power-cycle). The factory ADM 3.5.9 boots
   again with your existing volumes.
2. **External SPI programmer:** `docs/RECOVERY-RUNBOOK.md` option B.

Removing the USB stick alone does not bring ADM back — the stage-1 kernel
would boot and drop to its BusyBox shell if no Alpine boot files are found.

## 7. What remains to be validated on real hardware

The offline chain is complete (see `docs/STATUS.md`), but these still need
a board run:

- USB boot and kexec into Alpine on the real board (CE5300-patched
  `ehci-hcd`/`ehci-pci` and Etron xHCI quirks; QEMU only covers generic EHCI
  with a synthetic disk).
- LM63 fan control / DS1307 RTC via the ported `i2c-pxa-pci` and the actual
  I2C bus numbering (image assumes LM63 on `i2c-2` 0x4c, DS1307 on `i2c-3`
  0x68).
- LEDs/buttons/watchdog/SPI-flash, the CE5300 PWM channel mapping, and the
  CE image's DHCP/e1000/ahci paths.
- CEFDK shell `spi_flash rd/wr`/`tftp` rehearsal for the recovery path.

## Related documents

- `README.md` — project overview, quick start, CI artifacts.
- `docs/STATUS.md` — complete current status and open items.
- `docs/BOOTSTRAP.md` — stage-1 bootstrap details, QEMU tests, image notes.
- `docs/ALPINE-HW-PORT.md` — hardware port map (fan, RTC, LEDs, watchdog,
  SPI flash).
- `docs/RECOVERY-RUNBOOK.md` — mandatory pre-write recovery procedure.
- `docs/CEFDK-RE.md` — CEFDK shell reverse engineering and QEMU harness.
- `docs/ASLED-MAP.md` — LED→GPIO map and `tools/asled/asled-led.sh`.
- `docs/serial-console/` — serial console methodology and captures.
