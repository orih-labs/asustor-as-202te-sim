# Status

## Done

- Official AS-202TE image downloaded/extracted: `X86_3.5.9.RWM1.img`
  (kernel 3.4.26 i686, BusyBox 1.19.3, glibc 2.22, OpenSSL 1.0.2n,
  OpenSSH 7.9p1, PHP 5.6.30, Samba 4.4.3, lighttpd 1.4.29).
- RE of `fwupdate`/`libnasman`/`libmfh`: flow, checks, embedded image MD5
  rule, MFH format/entries/signature.
- Serial console decoded (user push `2bb47ee`): `ttyS0` is **115200 8N1 with
  inverted polarity**; full boot log captured and sanitized in
  `docs/serial-console/`. CEFDK/BIOS v0.28, RedBoot 1.0023, Linux 3.4.26,
  ADM 3.5.9.RWM1 and an interactive root console prompt are visible.
- Serial boot log gives the actual flash offsets: kernel `0x170aae`
  (0x27c730), initramfs/ramdisk `0x3ed1de` (0xc12278), `bl_params`
  `0xb15f0` (0x80000), script ending at kernel start.
- Simulator L1/L2 in `sim/`:
  - `tools/fwimg.py` — `.img` parse/verify/build/sidecar (build accepted by
    real `fwupdate`).
  - `tools/mfhtool.py` — raw MFH parse/build/verify/re-sign/append-script/
    remove-script/selftest (4 copies at 0x80000, 0x14 header, 32-byte
    entries, SHA-256 at +0x1e0). Layout cross-checked 2027-01-01 against
    openHC live CE5300 tables and CEFDK `mfh add script` output (their
    append test hash reproduced byte-for-byte); `board_sim.py` now verifies
    all four SHA-256 copies after update and rollback.
  - `tools/sandbox.sh` — proot + qemu-i386 isolation with private tmpfs
    `/dev/shm`.
  - `tools/l2test.py` — `check_fw_valid` exit-code matrix: ALL PASS (9 cases).
  - `tools/l2update.py` — **full simulated `fwupdate fwupdate` flow PASS**:
    real fwupdate writes MFH, kernel, ramdisk, autoscript and sysparam into a
    fake 16 MB MTD with reconstructed AS-202TE layout (exit 0).
  - `mtdmock/fakemtd.c` — freestanding i386 `LD_PRELOAD` shim for
    `MEMGETINFO`/`MEMERASE`.
  - `tools/l2bootstrap.py` — real `fwupdate` update flow on the custom
    bootstrap `.img`: **PASS**.
- L3 bootstrap (offline, QEMU):
  - Patched `asustor-kbl` Linux 3.4.26 for gcc 14/binutils 2.44
    (`bootstrap/patches/`), built stage-1 `bzImage` + external initramfs with
    `bootstrap/init` (USB by label/UUID, `/dev/sd*` fallback).
  - `bootstrap/kbl_recovery.config` (based on the official ASUSTOR
    `linux-3.4.26-i386.config` from `asgpl`) adds recovery-probe kernel
    support to stage-1: SPI-NOR `ce5xx-spi-flash` + `MTD_M25P80` (`/dev/mtd*`
    for a read-only 16 MB dump before kexec), SATA/AHCI + SCSI disk, MD
    RAID0/1/10/456 and ext4 attributes; `test_bootstrap_l3.sh` and
    `test_alpine_usb_qemu.sh` re-validated **PASS** after the change.
  - `scripts/test_bootstrap_l3.sh`: QEMU i386 + synthetic ext4 USB (label
    `BOOTUSB`) + kexec into the official ADM 3.4.26 kernel as stage 2 —
    **PASS** (USB found, kexec load ok, stage-2 marker printed).
  - `bootstrap/init` extra modes (2026-12-30): `bootstrap=shell` and
    `bootstrap=dumpflash` (read-only SPI-NOR dump to serial as
    `base64(gzip())` between `___DUMP_BEGIN/END___` markers, and/or to a
    separate rw USB device via `dumpdev=/dumpuuid=/dumplabel=`; boot
    partition never written; `dumpafter=` control). QEMU logic test
    `scripts/test_bootstrap_dump.sh` — **PASS**; default kexec path
    re-validated (`test_bootstrap_l3.sh`, `test_alpine_usb_qemu.sh` PASS).
  - `docs/KERNEL-CONFIG-CHECKLIST.md`: parity/port checklist built from the
    official ASUSTOR `linux-3.4.26-i386.config` (`asgpl`), comparing
    bootstrap stage-1 and Alpine 3.25 x86 module availability.
  - `scripts/build_bootstrap_img.sh` + `sim/tools/l2bootstrap.py`: custom
    3.6.0.RAAA `.img` with bootstrap kernel/initramfs accepted and written by
    real `fwupdate` into fake flash, with correct new offsets, autoscript and
    POSIX `cksum` bootprop values — **PASS**.
  - `scripts/test_alpine_l3.sh`: full QEMU chain bootstrap -> kexec -> Alpine
    Linux **3.25.1 x86** (`7.3.9-0-lts`) + initramfs-lts -> ext4 root
    partition -> userspace marker on ttyS0 — **PASS** (~25 s).
  - `scripts/build_alpine_usb.sh` + `scripts/run_alpine_usb_qemu.sh`: 256 MB
    validation USB image with OpenRC, serial getty/login (bench `root`/`root`),
    DHCP networking on `eth0`, sshd (bench password + test key), and full
    Alpine 3.25.1 rootfs; validated interactively in QEMU through
    bootstrap/kexec to `as202te:~#` login, and via QEMU user-net e1000 +
    hostfwd SSH login (`SSH_OK`, `uid=0(root)`, `eth0 10.0.2.15`). Image also
    carries SATA AHCI/libata, RAID (mdadm + raid0/1/10/456 modules) and
    network/PHY modules; automated validation in
    `scripts/test_alpine_usb_qemu.sh` — **PASS**. Output in gitignored
    `out/alpine-usb/`. `BENCH_MODE=0` (production) builds the same image
    with the root password locked (or `ROOT_PW_HASH`),
    `PasswordAuthentication no` / `PermitRootLogin prohibit-password` and an
    operator-provided `SSH_PUBKEY`; verified by build.
  - `fwimg.py` sidecar `.cksum` generation fixed to use real POSIX `cksum`
    (not zlib crc32).
- `docs/L2.md` documents the whole L2 stack, MFH format, reconstructed flash
  layout and test result.
- ADM 3.5.9 system reverse engineering documented in
  `docs/ADM-REVERSE-ENGINEERING.md`:
  - boot/service graph (`rcS.raminitfs`, built-in services, FU/rcOnce/rcReset,
    safemode, Media vs Pure NAS `chknasmode`);
  - hardware map and control paths: AHCI SATA, e1000 `8086:2e6e`, CE5300 EHCI
    + Etron `1b6f:7023/7052` xHCI, S25FL129P1 16 MiB SPI NOR
    (`ce5xx-spi-flash`), 4x PXA I2C `8086:2e68`, DS1307 RTC at I2C bus 3/0x68,
    LM63 fan controller at bus 2/0x4c, CE5300 GPIO `8086:2e67` (buttons
    GPIO 11/13/14), CPU temp via MSR `0x19c`, `/proc/asled`, `/proc/asbuzzer`,
    AU6004T external-box driver;
  - standard storage primitives (mdadm RAID, sgdisk/parted, ext4/btrfs,
    `/dev/md0`->`/volume0`, `/dev/mdN`->`/volumeN`), shared memories
    (`.nas.summary` 0x3a18, `.nas.diskstat` 0xee0, `.nas.partstat` 0xff0,
    `/HALINFO`, `.emboard.status`), named semaphores and `confutil`;
  - web stack (lighttpd + ExtJS CGI + portal APIs, login.cgi sessions, PAM
    with optional `pam_google_authenticator`, login.log/passport.conf);
  - update/recovery hooks (`fwupdate`, `/proc/mtd_access`, FU scripts,
    `/mnt/booting` recovery copy, `/etc/safemode`, recovery button mask).
- Alpine validation image updated with the hardware-monitor/filesystem
  modules identified by RE: `msr`, `coretemp`, `lm63`, `rtc-ds1307`,
  `i2c-dev`, `regmap-i2c`, `btrfs` + `libblake2b`; rebuilt and revalidated
  in QEMU (`scripts/test_alpine_usb_qemu.sh` — **PASS**).
- **ADM hardware-utility port map** documented in
  `docs/ALPINE-HW-PORT.md`: the official ASUSTOR GPL kernel drop
  (`asgpl`/`ADM3.0.0`, kernel 3.4.26 i686) was downloaded and inspected; the
  CE-specific drivers exist **only** there (newer ADM 4.x/5.x drops are
  x86_64 Atom and carry none of them). GPL sources copied into
  `drivers-ce/` (i2c-pxa + ASUSTOR `i2c-pxa-pci` CE5300 fork, intelce-gpio,
  ce5xx_spi_flash, intelce_wdt). Key findings:
  - buzzer is a standard PC speaker (PIT `0x42/0x43` + gate `0x61`) —
    Alpine has `PCSPKR=m`, works natively;
  - fan (LM63 at i2c-2 `0x4c`) is driven by ADM through plain `/dev/i2c-*`
    i2c-dev ioctls — only the I2C controller needs porting (mainline
    `i2c-pxa-pci` matches PCI `0x2e68` but now requires DT; ASUSTOR's fork
    does not and has the CE5300 `iwcr` workaround);
  - LEDs/buttons go through the GPIO controller `8086:2e67` whose driver
    source (`intelce-gpio.c`, 332 lines) is GPL-published;
  - much of the ADM HAL ("Milstead" backend) is raw userspace port-I/O
    (`ioperm` + `in/out`, CMOS scratch at `0x70/0x71`) — kernel-version
    independent.
- `docs/serial-console/` contains the decoded boot log, methodology, raw
  captures, and `NEXT-STEPS.md` with the read-only flash dump plan.
- **Verified factory flash dump** obtained and layout confirmed
  (`local-runs/mtd0.bin`, gitignored; see
  `captures/21_flash-layout-verified.md`): signed MFH at `0x80000`, autoscript
  at `0x80800`, CEFDK bootprop at `0x80170+`, sysparam at `0xb65f0`,
  kernel `0x170aae`/`0x27c730`, initramfs (XZ) `0x3ed1de`/`0xc12278`.
- `l2update.py` + `l2bootstrap.py` accept `SIM_FLASH_BASE` (factory flash
  seed); the real `fwupdate` update flow was run over the factory layout:
  - official-size update: **PASS**
    (`captures/23_l2update-factory-flash-PASS.log`);
  - custom bootstrap `.img` update: **PASS**
    (`captures/24_l2bootstrap-factory-flash-PASS.log`) — autoscript reused
    in place at `0x80800`, MFH entries updated, **bootprop fields updated by
    fwupdate when the kernel/initramfs geometry changes** (kernel size,
    initramfs offset+size, 32-byte blob), CEFDK region untouched, all changed
    bytes inside the expected regions; post-flash saved to
    `local-runs/post-bootstrap-flash.bin`.
- `scripts/test_bootstrap_l3_flash.sh`: boots the kernel/initramfs payload
  extracted from the post-bootstrap flash in QEMU — **PASS**:
  stage-2 handoff (`captures/26_...stage2-PASS.log`) and full chain to
  Alpine 3.25.1 + SSH (`captures/25_...-PASS.log`). Chain closed offline:
  real dump -> verified layout -> real fwupdate custom update over factory
  layout -> post-flash payload boots and kexecs into Alpine.
- **CE-mode Alpine USB image** (`CE_MODULES=1 scripts/build_alpine_usb.sh`):
  builds for the current Alpine repo kernel (`7.3.11-0-lts`, from the
  `linux-lts` apk, sha256-pinned) instead of the older pinned netboot
  kernel, embeds all out-of-tree CE modules (`out/ce-drivers`, including
  `i2c-pxa`/`i2c-pxa-pci` and `pwm-ce5300`) and the CE5300-patched
  `ehci-hcd`/`ehci-pci` pair (`out/ce-ehci`, replacing the stock modules) in
  the initramfs and rootfs module trees, and adds the hardware bring-up
  services:
  - `asustor-hwsetup` (boot, oneshot): explicitly loads the i2c modules and
    `pwm-ce5300` (deterministic, verbose - the generic `modules` service uses
    `modprobe -q` and its ordering is flaky for out-of-tree modules), then
    instantiates the LM63 fan controller (i2c-2 0x4c) and the DS1307 RTC
    (i2c-3 0x68) through the standard sysfs `new_device` interface;
  - `asustor-fan` (default): conservative fan-control loop over the lm63
    hwmon device (40/60/80/100% PWM steps by CPU temperature, fail-safe to
    100% if the fan reports 0 RPM with PWM>0; loops idle on machines
    without the LM63). The curve must be re-validated on real hardware
    before unattended use.
  Boot-critical modules are now dependency-derived for the 7.3.11 kernel
  (scsi_mod/scsi_common, usbcore/ehci/xhci chain, af_packet, e1000, i2c
  core/smbus, hwmon); the default (7.3.9) build keeps its previously
  validated module set byte-compatible. Validated in QEMU:
  `scripts/test_alpine_usb_qemu.sh` **PASS** in both modes (CE capture
  `29_alpine-usb-ce-modules-PASS.log`), with i2c modules, `pwm-ce5300` and
  the patched out-of-tree EHCI modules verified loaded in the guest over SSH.
- **intelce-gpio ported and validated** (same pipeline as the i2c
  modules): modern gpiolib port of the CE53xx public GPIO controller
  (PCI `8086:2e67`, 4 banks x 32 GPIOs, CE5300 register model), reduced
  to LED/button use (no IRQ/PM in v1); originals kept in
  `drivers-ce/gpio/reference-3.4-fork/`. Builds alongside the i2c
  modules (`scripts/build_ce_drivers.sh`) and loads/unloads on the real
  Alpine kernel in QEMU (`captures/32`).
- **Watchdog + SPI-flash controller ports done** (`captures/33/34`):
  `intelce-wdt` (modern watchdog_core, PCI 0x094A) and `ce5xx-sflash`
  (modern spi_master transfer_one_message, PCI 0x08a0, legacy CSR mode,
  flash device instantiated via spi_new_device for the m25p80 stack);
  originals in `reference-3.4-fork/`. All six CE modules now build
  together (`scripts/build_ce_drivers.sh`) and load/unload on the real
  Alpine kernel in QEMU.
- **CE5300 PWM port + CE5300 EHCI quirks (openHC)**:
  - `drivers-ce/pwm/pwm-ce5300.c` ports openHC's 4-channel CE5300 PWM driver
    (`8086:089f`, 27 MHz tick) to the 7.3.11 pwmchip API. Builds,
    loads/unloads, and in the `CE_QEMU_TEST` variant binds a QEMU PCI device
    and registers `pwmchip0` (`scripts/test_ce_bind_qemu.sh` **PASS**). The
    CE image loads it without writing any channel (AS-202TE fan channel
    mapping unverified; LM63 remains the primary fan path).
  - `drivers-ce/ehci/openHC-0014-*.patch` are applied by
    `scripts/build_ce_drivers.sh` to Linux `v7.3.11` EHCI sources and built
    out-of-tree (`out/ce-ehci/ehci-hcd.ko`, `ehci-pci.ko`; `genksyms` is now
    rebuilt as an ELF64 host tool by the script). The pair skips the SBRN/
    port-wake reads that shadow BAR3 on TDI `192e:0101` rev >= 6 and adds
    `has_hostpc` + `has_usbmode_ex`; the CE image replaces the stock modules
    with them. `scripts/test_ce_ehci_qemu.sh` (QEMU `-device usb-ehci`)
    asserts `USB 2.0 started` (not `USB 0.0`) and clean unload — **PASS**.
  - `bootstrap/patches/kbl-ce5300-ehci.patch` applies the same skip +
    `USBMODE_EX` host-mode readback to the 3.4.26 stage-1 kbl kernel;
    `scripts/build_bootstrap.sh` applies it and the QEMU bootstrap/USB tests
    re-passed (`test_bootstrap_l3.sh`, `test_alpine_usb_qemu.sh`).
- **CE i2c driver port implemented and validated** (follow-up on
  `docs/ALPINE-HW-PORT.md`): `i2c-pxa` + `i2c-pxa-pci` (Linux `v7.3.11`
  base + openHC patches) build out-of-tree against the Alpine
  `linux-lts-dev` headers with `scripts/build_ce_drivers.sh` and load /
  unload on the real Alpine `7.3.11-0-lts` kernel in QEMU
  (`scripts/test_ce_drivers_qemu.sh`, capture
  `28_ce-i2c-modules-PASS.log`). CI pipeline added
  (`.github/workflows/ci.yml`: bash syntax + python compile + TFTP smoke
  test, and the CE i2c build + QEMU test; hardened: read-only permissions,
  non-privileged triggers, SHA-pinned checkout, no event interpolation in
  `run:` blocks; dependabot keeps the pins fresh).
- **ADM web UI simulator** (`scripts/run_adm_web.sh`): the REAL ADM
  lighttpd 1.4.29 + webman CGIs run inside the L2 sandbox (qemu-i386 +
  proot) and are reachable from the host browser
  (`http://127.0.0.1:8000/`, `ADM_WEB_PORT=` to change):
  - `GET /index.cgi` -> the real first-boot redirect to `/initial/`;
  - `GET /initial/index.cgi|init.page|init.js|resources/...` and
    `/jslibs/ext-5.0.1/...` all render (ExtJS setup wizard HTML, theme CSS,
    locale JS) against the seeded `/dev/shm` mocks — automated check in
    `scripts/test_adm_web_qemu.sh` **PASS**
    (`captures/27_adm-web-sim-PASS.log`);
  - `sandbox.sh` gained `SIM_EXTRA_BINDS` ("host:guest" pairs) for binding
    the extracted builtin tree;
  - `ADM_WEB_PORTAL=1` additionally binds `extracted/builtin_root` at
    `/usr/builtin` and sets `LD_LIBRARY_PATH=/usr/builtin/lib` for the
    portal CGIs: `portal/index.cgi` loads and executes (verified by
    rendering `init.page` through the register path); the full login page
    needs `/usr/builtin/etc/login/login_template.conf`, which the ADM
    runtime generates and the official `.img` does not contain —
    documented follow-up, not needed for the first-boot wizard path.
- **Recovery runbook** documented in `docs/RECOVERY-RUNBOOK.md`, built from
  the verified dump: CEFDK shell commands proven in the factory bootloader
  itself (`spi_flash rd/wr`, `ymodem`, `tftp`, `ip set`, `md5`/`sha`,
  `mfh`, `bootflash`/`bootkernel`), plus the external SPI programmer option —
  the concrete gate before any real flash write.
- Repository synced at https://github.com/orih-labs/asustor-as-202te-sim.

## Blockers / open items

- **Real 16 MB SPI flash dump obtained and verified** (`local-runs/mtd0.bin`,
  gitignored); the previously unknown MFH entry ranges are now resolved in
  `captures/21_flash-layout-verified.md`. A documented recovery path exists
  (`docs/RECOVERY-RUNBOOK.md`, from the bootloader's own command set) —
  rehearsing it on hardware (TFTP/YMODEM restore + md5 verify) is the last
  gate before any real flash write. CEFDK loader validation on hardware
  remains after that.
- Serial **TX** path (`inverted-uart.ps1 send/terminal`) still needs a live
  check (press Enter at the ADM console prompt) and confirmation of the
  board-side RX/TX wiring.
- CEFDK/RedBoot loader behavior itself cannot be emulated in QEMU; the L3
  tests validate the post-flash payload (kernel+initramfs at the real
  offsets), not the CEFDK boot path. Hardware validation is still gated on a
  proven recovery path.
- HDMI boot console still requires a custom kernel display/fbcon port
  (stock kernel lacks fbcon/simplefb; SMD/GDL modules are proprietary and
  loaded late in Media mode).
- Full QEMU chain to Alpine 3.25.1 userspace is **PASS**. Remaining offline:
  harden the production Alpine USB image/system config (`BENCH_MODE=0`
  already removes bench credentials) and validate on real hardware after the
  flash recovery rehearsal.
- Real hardware driver support in Alpine is implemented and QEMU-validated
  (`docs/ALPINE-HW-PORT.md`): I2C (`i2c-pxa`/`i2c-pxa-pci`), GPIO, watchdog,
  SPI-flash, CE5300 PWM (openHC port, no automatic writes), CE5300-patched
  EHCI host modules (CE image + stage-1 bootstrap), buzzer (stock PC
  speaker), LED map (`docs/ASLED-MAP.md`), and LM63 fan/RTC bring-up
  services. Still to validate on the board: real I2C bus numbering/LM63 fan
  loop, RTC, LEDs/buttons, watchdog, SPI flash read, PWM channel mapping and
  EHCI USB boot/kexec.
- Note: the rebuilt 3.4.26 kernel works direct in QEMU and as kexec stage 1,
  but hangs in QEMU if used itself as the kexec stage-2 target; the official
  ADM kernel and Alpine 7.3.9 kernel work as stage 2. See `docs/BOOTSTRAP.md`.
- Do **not** write real SPI flash until a full dump/backup and recovery path
  are proven.
