# ADM 3.5.9.RWM1 reverse engineering (AS-202TE / CE5300)

This document records what was learned by statically analysing the official
ADM 3.5.9.RWM1 firmware for the AS-202TE:

- the extracted `initramfs` and `builtin.tgz` (run `/init`, `/etc/init.d/S*`,
  `/usr/sbin/*`, `/usr/lib/*.so`, `/usr/builtin/...`);
- the decompressed 3.4.26 `vmlinux` and kernel modules (`asleddrv.ko`,
  `au6004t.ko`, `pal_linux.ko`, `etxhci-hcd.ko`, `etuas.ko`);
- the ASUSTOR Linux 3.4.26 kernel source (`liwei/asustor-linux-3.4.26` /
  `asustor-kbl`) for the GPL drivers;
- the decoded serial boot log in `docs/serial-console/`.

No vendor binaries, modules, rootfs files or firmware images are committed to
this repository. Analysis was done offline with `strings`, `readelf`, `nm`
and `objdump -d`; all extracted files stay outside git.

## Credits and relationship to prior work

This document is a synthesis and AS-202TE-specific cross-check, not a claim
that all findings are original. Several pieces were already published or
available in earlier work; credit and references:

- **ASUSTOR official firmware and GPL kernel source**: the analysis uses the
  official `X86_3.5.9.RWM1.img` (ASUSTOR download server; SHA-256 in the
  project README) and the ASUSTOR Linux 3.4.26 source tree mirrored by
  **liwei/asustor-linux-3.4.26**
  (https://github.com/liwei/asustor-linux-3.4.26). The GPL drivers there
  (`e1000` PHY patch, `intelce_gpio`, `ce5300-gpio`, `i2c-pxa-pci`,
  `ce5xx_spi_flash`, `intelce_wdt`, `etxhci*`, `arch/x86/pci/
  intel_media_proc_gen3.c`) are the primary source for the controller
  details in section 2.
- **liwei/asustor-kbl** (https://github.com/liwei/asustor-kbl): kexec
  bootstrap for AS-204TE, ASUSTOR 3.4.26 patches/defconfig and the e1000
  PHY-mode change; our stage-1 bootstrap and QEMU tests build on it.
- **liwei/asustor-xpenology** (https://github.com/liwei/asustor-xpenology):
  copy of the GPL CE5300/CE2600 SPI flash driver (`ce5xx_spi_flash.c`,
  `ce5xx_spi_slv.{c,h}`) used in the SPI note in section 2.5.
- **openHC — CE5310/CE5335 on modern Linux**
  (https://telaak.dev/openHC/, https://github.com/The1TrueJoe/openHC):
  prior art for running Linux 7.x on the CE5300 family, including CEFDK/MFH,
  UART, `gpio-intelce`, PXA I2C, `pwm-ce5300`, `spi-ea-ce5xx`, e1000 and
  SGX545. The board is different (Control4, no SATA/AS-202TE), so this
  project still has to validate AS-202TE-specific paths.
- **mologie — "Reviving an ASUSTOR NAS" (AS-202T)**
  (https://mologie.github.io/blog/hardware/2018/03/01/reviving-an-asustor-nas.html):
  early work on the AS-202T/AS-202TE family `.img`, mini-OS, `fwupdate`,
  `libnasman`/`libmfh` and the warning that no documented recovery method
  exists. Our L2 simulator and flash-layout analysis build on this.
- **rgsilva.com — ASUSTOR ADM reverse engineering (AS3104T, parts 1 and 2)**
  (https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-1/ and
  https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-2/) and
  **rgsilva/asustor-tools** (https://github.com/rgsilva/asustor-tools):
  prior RE of shared memories (`.nas.summary` `0x3a18`, `.nas.diskstat`
  `0xee0`, `.nas.partstat` `0xff0`), VM/LD_PRELOAD techniques and the
  `libnhal` fan-control API. Those shared-memory sizes were independently
  checked against our ADM 3.5.9 binaries.
- **mafredri/asustor_as-6xxt** (https://github.com/mafredri/asustor_as-6xxt),
  **mafredri/asustor-platform-driver**
  (https://github.com/mafredri/asustor-platform-driver) and
  **mafredri/lcm** (https://github.com/mafredri/lcm): reference for
  ASUSTOR LED/button/fan platform drivers and LCM protocol on other models
  (AS-6xx/AS31xx; not CE5300/AS-202TE).
- **ruza.eu — AS3102T to Debian 13**
  (https://ruza.eu/articles/asustor-as3102t-debian.html): reference for
  replacing `emboardmand` with userland scripts and handling fan/LEDs on
  another ASUSTOR model.
- **This repository's earlier notes**:
  `docs/PRIOR-ART.md` (literature survey), `docs/RESEARCH-NOTES.md`
  (rgsilva/openHC comparisons and shared-memory offsets),
  `docs/L2.md` (image/MFH/fwupdate RE), `docs/serial-console/`
  (decoded boot log and hardware log lines) and `docs/BOOTSTRAP.md`
  (stage-1/bootstrap/Alpine chain).

Contributions specific to this document: tying the ADM 3.5.9 userland
binaries/libraries to the AS-202TE board paths (LM63/RTC/MSR/GPIO/buttons,
`asleddrv` `/proc/asled`, `au6004t`, `fanctrl`/`ecctrl`/`emboardmand`),
the initramfs service and recovery/FU graph, storage/volume and shared-memory
inventory from `libnasman`/`libgeneral`/`libndal`, the lighttpd/portal/auth
map, and the Alpine kernel/module gap analysis.

## 1. Boot flow and service graph

### 1.1 From CEFDK to BusyBox init

1. CEFDK / RedBoot load the kernel and initramfs from SPI NOR according to the
   MFH layout documented in `docs/L2.md`.
2. Kernel mounts the embedded initramfs (loaded from flash at `0x3ed1de`).
   Its `/init` sources `/etc/script/lib/command.sh` and `apkg_path.sh`, then
   `exec /sbin/init` (BusyBox init).
3. `/etc/inittab` runs sysinit actions: `busybox --install -s`, `mount -a`,
   `sysctl -p`, `mdev -s`, `ldconfig`, `depmod`, `/etc/script/sysinit.sh`
   (which points `/etc/init.d/rcS` at `rcS.raminitfs`), then
   `/etc/init.d/rcS`.
4. An interactive root shell is available on the serial console:
   `::askfirst:/bin/sh`; the serial getty line is commented out.

### 1.2 `rcS.raminitfs` — early boot services

`/etc/script/rcS.raminitfs` runs `/etc/init.d/S??*` in numeric order:

| Script | What it starts / does |
|---|---|
| `S10init_modules` | `insmod pal_linux.ko`, then `insmod etxhci-hcd.ko` |
| `S11nasmand` | `nasmand`, then `fwupdate start` |
| `S12netmand` | `netmand` (network configuration daemon) |
| `S14lcmd` | `lcmd` (LCM front-panel daemon; logs "This Model is not support LCM!" on AS-202TE) |
| `S15fan` | `/usr/sbin/fanctrl -as70fan` |
| `S21stormand` | `raidmand -daemon`, `stormand -daemon`, `stormand -startup` |
| `S41crond` | BusyBox `crond` (crontabs under `/usr/builtin/etc/crontabs`) |
| `S41lighttpd` | `lighttpdutil loadconf` + `lighttpd -f /usr/etc/lighttpd/lighttpd.conf` |
| `S41ssh` | generates host keys if needed and starts `sshd` if `/etc/nas.conf [Sshd] IsEnabled` is not `No` |
| `S42hostmand` | `hostmand` (host/network/name/time management) |
| `S93emboardmand` | `ecctrl -adj_it87`; `modprobe asleddrv`; `modprobe au6004t`; `emboardmand` |
| `S99chk_config` | creates `rcS`/`rcK`/`S00runOnce` symlinks for `/usr/builtin` and `/usr/local` if those trees exist |
| `S99crontab_check` | `crontab_check` |
| `S99watchmand` | `watchmand` (daemon watchdog) |

When a system/filesystem update was detected, `rcS.raminitfs` also runs
`/etc/script/FU??*` once (`Initial=1` in `/etc/nas.conf [Basic]` and
`Lastversion != Version`), and `/usr/builtin/etc/script/FU??*` afterwards.
`rcOnce` executes and deletes `/usr/builtin/etc/script/O??*`.

After the early services, `rcS.raminitfs` executes
`/usr/builtin/etc/init.d/rcS` (`rcS.builtinfs`, symlinked by `S99chk_config`),
which starts the built-in services from `/usr/builtin/etc/init.d/S??*`:
sysstat/sound/CD-ROM modules (`S02sys_modules`), rsyslog, NFS, Samba, iSCSI,
rsync, login/user daemons, nginx/apache, FTP/SFTP, CUPS, VPN, DHCP server,
App Central, etc. The Media/SMD stack `S99intel_smd_init` is one of these
built-in scripts, but it immediately returns unless `chknasmode` reports
`Media mode`.

At the end of `rcS.raminitfs`, the system plays the power-on buzzer
(`buzzctrl -poweron`), logs the boot to syslog and runs
`stormand -volstat`.

### 1.3 Event/state hooks and recovery helpers

- `/etc/script/rcHotPlug` dispatches mdev hotplug events to
  `H??*` scripts in `/etc/script`, `/usr/builtin/etc/script` and
  `/usr/local/etc/script`.
- `/etc/script/rcNetwork` dispatches network events (`name-set`, `if-up`,
  `if-down`, `ipv4-add`, `ipv4-remove`) to `N??*` scripts.
- `/etc/script/rcSysEvent` dispatches system-volume state events
  (`sysvol-ready`, `sysvol-stopping`, `sysvol-stopped`, `sysvol-deactivating`,
  `sysvol-deactivated`) to `Y??*` scripts.
- `/etc/init.d/rcReset` (symlinked as `rcR`) runs `R??*` scripts after a
  system-volume reset, with argument `pre-reset` or `reset`.
- `S11nasmand` (`stop`), `S12netmand` (`stop`) and `S93emboardmand` skip
  certain shutdown actions while `/etc/safemode` exists. This directory is
  the ADM safe-mode marker.
- Boot state: `nasmand` creates the `/var/log/bootup.log` phase/progress
  entries via `confutil`; `watchmand` restarts daemons (`guarddogd`, etc.).

### 1.4 Pure NAS vs Media mode (`chknasmode`)

`/usr/sbin/chknasmode` is a thin wrapper around `_Z14Check_Nas_ModePiS_S_`
in `libnasman.so`. It prints `NAS mode (configure)` and
`NAS mode (run-time)` plus `Reserved memory (MB)`.

Static analysis of `Check_Nas_Mode`:

- It calls `Probe_Nas_Pch`, then `Get_System_Reserved_Memory_Size`, and parses
  `/proc/cmdline` for `phymem=` and `memmap=` tokens (strings in
  `libnasman`: `phymem=`, `memmap=`, plus templates `phymem=1024M`,
  `memmap=1023M@1M`, `memmap=711M@1M`).
- Mode values correspond to the strings: `Not Support`, `Pure NAS` and
  `Media mode`.
- `S99intel_smd_init` only runs when the run-time mode is `Media mode`; the
  captured boot log did not load the SMD modules, so the default NAS operation
  on this unit is effectively Pure NAS (validate with `/usr/sbin/chknasmode`
  from the live ADM shell).

### 1.5 Captured boot-log observations

The decoded boot log (`docs/serial-console/boot-log-3.5.9.RWM1.txt`) agrees
with the static service graph:

- `pal_linux` reports `Device: CE5300`, `Stepping: D0`.
- `etxhci-hcd` binds `0000:03:00.0` (Etron xHCI).
- `pal_linux` is loaded first; `etxhci-hcd` second.
- `nasmand` segfaulted once in the captured boot (`ip 0804a5ef`), while
  `stormand`, `raidmand` and `emboardmand` continued; this was not
  investigated further (possibly caused by missing disk/volume state).
- `asleddrv` loaded and tainted the kernel (`license 'ASUSTOR'`).
- `/etc/init.d/rcS` later reported `/usr/bin/rsync` and
  `/usr/sbin/bios_update_util` as not found in that particular rootfs state.
- The booted system reached `Please press Enter to activate this console.`

## 2. Hardware inventory and control paths

This is the most useful part for replacing ADM with a modern kernel.

### 2.1 Summary table

| Subsystem | Hardware / interface | ADM driver/interface | Alpine Linux 3.25 x86 status |
|---|---|---|---|
| CPU | Intel Atom CE5310 @ 1.20 GHz (4 logical CPUs; Evansport/CE5300 family) | 3.4.26 kernel | modern kernel boots in QEMU; real hardware pending |
| SATA | 2-port AHCI at `0000:00:0e.0` (3 Gbps) | mainline `ahci` | `ahci`/`libahci`/`libata` present in image; class alias matches |
| Ethernet | Intel CE5300 GBE `8086:2e6e` at `01:0c.0` | patched `e1000` ("Real Phy Mode") | mainline `e1000` supports `2E6E`; module present |
| USB 2.0 | 3x CE5300 EHCI `01:0d.0/.1/.2` | mainline `ehci_hcd` | CE image replaces stock `ehci-hcd`/`ehci-pci` with CE5300-patched builds (openHC 0014); QEMU-validated, hardware pending |
| USB 3.0 | Etron xHCI `1b6f:7023` (EJ168) / `1b6f:7052` (EJ188) at `03:00.0` | vendor `etxhci-hcd` | `xhci-pci` class alias `0c0330` matches; real-hardware quirks TBD |
| USB storage | EHCI/xHCI + `usb-storage`/`uas` | mainline + vendor `etuas` | modules present |
| SPI NOR | Spansion `S25FL129P1` 16 MiB at `01:17.0` | vendor `ce5xx-spi-flash` + `m25p80` | out-of-tree `ce5xx_sflash` ported (QEMU-validated); only needed for Linux flash access, not USB boot |
| I2C | 4x PXA I2C adapters `8086:2e68` | `i2c-pxa-pci` (`i2c-0..3`) | out-of-tree `i2c-pxa` + `i2c-pxa-pci` ports (QEMU-validated); hardware bus numbering pending |
| RTC | `ds1307` at I2C bus 3 addr `0x68` | `rtc-ds1307` | module present; CE image instantiates it once I2C is up |
| Fan | LM63 at I2C bus 2 addr `0x4c` | `libnhal` `Lm63_*` via `/dev/i2c-2` | module present; CE image instantiates it + conservative fan loop once I2C is up |
| CPU temp | MSR `0x19c` (`IA32_THERM_STATUS`) | `libce5300drv` `/dev/msr0..3` | `msr`/`coretemp` modules added to image; works without board I2C |
| PWM | CE5300 PWM controller `01:0b.6` (`8086:089f`) | `libce5300drv` `/dev/mem` | openHC-based 4-channel `pwm-ce5300` port (QEMU-validated); AS-202TE fan channel unverified, loaded read-only |
| GPIO | CE5300 GPIO `8086:2e67` BAR0, 4 banks x 32 | vendor `intelce_gpio` + `libce5300drv` `/dev/mem` | out-of-tree `intelce_gpio` port (QEMU-validated); LED/button hardware pending |
| LEDs | `/proc/asled`, CE5300 GPIO | vendor `asleddrv` module + `libnhal` | `asleddrv.ko` RE'd (`docs/ASLED-MAP.md`); `tools/asled/asled-led.sh` over GPIO |
| Buzzer | `/proc/asbuzzer` | vendor `asbuzzer`/CE GPIO path | standard PC speaker; `pcspkr` + `buzzctrl` (built, QEMU/boot path untested on real speaker) |
| Watchdog | CE5300 watchdog | vendor `intelce_wdt` | out-of-tree `intelce_wdt` port (QEMU-validated); optional |
| HDMI/video | CE5300 display/SMD/GDL in Media mode | proprietary `ismd*`, `gdl_server`, `galcore`, `pvrsrvkm` | out of scope for Alpine NAS; separate kernel port |

### 2.2 SATA / AHCI

- Boot log: `ahci 0000:00:0e.0: AHCI 0001.0300 32 slots 2 ports 3 Gbps`.
- The controller is a standard AHCI PCI device (generic class match), so the
  mainline `ahci` driver should bind on Alpine. `ahci.ko` in Alpine 3.25 has
  the generic alias `pci:v*d*sv*sd*bc01sc06i01*`.
- `/sbin/mdadm` in the initramfs is standard mdadm; see section 3.

### 2.3 Ethernet (e1000 + CE5300 GBE)

- Boot log: `e1000 0000:01:0c.0: eth0 ... Intel(R) PRO/1000 Network
  Connection`, preceded by `GBE working in Real Phy Mode`.
- The 3.4.26 kernel source identifies the CE5300/CE4100 GBE PCI ID as
  `0x2E6E` (`E1000_DEV_ID_INTEL_CE4100_GBE`) in the e1000 driver.
- The ASUSTOR e1000 patch only changes CE2600 PHY-mode detection
  (`detect_phy_mode` reads a GMUX switch register); CE5300 is always
  `REAL_PHY`. Therefore the mainline e1000 driver should work unchanged.
- Alpine `e1000.ko` includes `alias=pci:v00008086d00002E6E...` and is present
  in the base initramfs used by our USB image.
- Boot log shows only one `eth0` at `01:0c.0`; the second RJ45 port (if
  populated) needs to be confirmed from `lspci -nn` on the live system.

### 2.4 USB controllers

- CE5300 provides three EHCI controllers at `0000:01:0d.0`, `.1`, `.2`
  (boot log: `ehci_hcd 0000:01:0d.*`). They are TDI `192e:0101` rev >= 6
  cores whose PCI config `0x60` bytes shadow BAR3; the vendor boot log shows
  `USB 0.0 started` for all three. The stock Alpine `ehci-pci` has the same
  problem, so the CE image ships the openHC 0014-patched `ehci-hcd`/`ehci-pci`
  pair (skip SBRN/port-wake reads, `has_hostpc` + `has_usbmode_ex`); the
  stage-1 bootstrap carries the same fix.
- Etron xHCI at `0000:03:00.0` is driven by ASUSTOR's `etxhci-hcd.ko`, a
  vendor fork of xHCI with embedded Etron EJ168/EJ188 init blobs
  (`etxhci-ej168v0.0660.c`, `etxhci-ej188v0.01.00.900.c`). The vendor driver
  matches by PCI class `0c0330` and handles device IDs `1b6f:7023` and
  `1b6f:7052`.
- Alpine's mainline `xhci-pci.ko` also has the generic class alias
  `pci:v*d*sv*sd*bc0Csc03i30*`, so it will bind to the Etron controller.
  Whether the mainline driver needs Etron-specific quirks on this board still
  has to be tested on real hardware.

### 2.5 SPI NOR flash

- Boot log: `m25p80 spi1.0: s25fl129p1 (16384 Kbytes)` on
  `ce5xx-spi-flash 0000:01:17.0`.
- The flash is a Spansion S25FL129P1, 16 MiB. The controller driver is the
  ASUSTOR/Intel GPL driver `drivers/spi/ce5xx_spi_flash.c` in the 3.4.26
  source. It is not in mainline Linux / the Alpine x86 kernel.
- We do not need flash access from Alpine for USB boot (the stage-1 bootstrap
  already lives in flash), but the 16 MB dump/recovery work still relies on
  ADM's `/dev/mtd*` + `libmfh` path or an external SPI programmer.

### 2.6 I2C, RTC and fan controller

- Boot log: four `PXA I2C adapter` instances (`i2c-0..3`) from PCI
  `8086:2e68` (`i2c-pxa-pci.c` in the 3.4.26 tree).
- `rtc-ds1307 3-0068`: DS1307-compatible RTC on I2C bus 3 at address `0x68`.
- `libce5300drv.so` and `libnhal.so`/`libgeneraldrv.so`:
  - Hardware I2C wrappers (`Init_I2C_Device`, `Read_I2C_Byte`,
    `Write_I2C_Byte`) open `/dev/i2c-%d` and use I2C_SMBUS ioctl `0x0720`.
  - `Lm63_Get_Fan(0, ...)` opens `/dev/i2c-2` and talks to address `0x4c`
    (LM63 fan controller). `Lm63_Get_Fan_Level`/`Lm63_Set_Fan` provide
    PWM/level access.
  - `Hal_Get_Platform_Identity` returns platform ID `2` for the CE5300 path
    (no known PCH entry from `Probe_Nas_Pch`); for ID 2,
    `Hal_Fan_Get_Speed`, `Hal_Fan_Get_Raw_Value` and
    `Hal_Fan_Set_Raw_Value` all dispatch to the `Lm63_*` functions.
  - `Hal_Adjust_Fan`/`Hal_Adjust_Tachometers` only call the IT87 functions for
    platform ID `0x18`; on ID 2 they are effectively no-ops.
- `fanctrl` is a small CLI around `Hal_Fan_Get_Speed`/`Raw_Value`:
  `-getfanspeed`, `-setfanpwm <fanid> <pwm>`, `-as70fan`.
- `ecctrl -temp` prints CPU and system temperature using sensor type 3 and 2:
  - CPU temperature comes from `Intel_CE_Get_CPU_Temp` in
    `libce5300drv.so`: it reads 8 bytes at offset `0x19c` from
    `/dev/msr0..3` (IA32_THERM_STATUS), requires bit 31 (valid), and computes
    `100 - ((value >> 16) & 0x7f)`; it keeps the highest value across CPUs.
  - System temperature (sensor type 2) returns 0 on platform ID 2 (no
    external sensor).
- Alpine gap: `CONFIG_I2C_PXA`/`i2c-pxa-pci` is not enabled in the Alpine
  x86 kernel, and no `i2c-pxa-pci.ko` is shipped in the Alpine 3.25 modloop.
  `drivers-ce/i2c/` now carries buildable out-of-tree `i2c-pxa` +
  `i2c-pxa-pci` ports (Linux 7.3.11 + openHC patches) built by
  `scripts/build_ce_drivers.sh` and validated load/unload in QEMU; the CE
  image embeds them and instantiates `lm63`/`ds1307` via sysfs. Real-hardware
  I2C bus numbering and fan behavior remain safety-relevant checks.

### 2.7 GPIO, buttons, LEDs and buzzer

- The CE5300 GPIO controller is PCI `8086:2e67`, BAR0, with 4 banks of 32
  GPIOs. Register layout from `drivers/gpio/ce5300-gpio.h`:

  | Offset (per 0x20-byte bank) | Register |
  |---|---|
  | `0x00` | output value |
  | `0x04` | output enable |
  | `0x08` | input value |
  | `0x0c` | interrupt status |
  | `0x10` | interrupt enable |
  | `0x14`/`0x18` | interrupt mode (level/edge) |
  | `0x1c` | pin mux control |

- ASUSTOR's `intelce_gpio` PCI driver registers `gpiochip0..3` (log:
  `intelce_gpio 0000:01:0b.1: CE5300 GPIO controller detected`).
- Userspace `libce5300drv.so` bypasses the kernel GPIO driver: it reads
  `/sys/class/pci_bus/0000:01/device/0000:01:0b.1/resource`, mmaps PCI BAR
  pages through `/dev/mem`, and manipulates the registers directly for
  `Intel_CE_Get_Gpio`/`Intel_CE_Set_Gpio`. The PWM controller is handled the
  same way via `0000:01:0b.6` (`Intel_CE_Get_Pwm`/`Intel_CE_Set_Pwm`);
  `drivers-ce/pwm/pwm-ce5300.c` instead exposes it as a standard pwmchip.
- Buttons (`Hal_Button_Get_Status`, platform ID 2) read these CE5300 GPIOs:

  | Button ID | GPIO |
  |---|---|
  | 1 | 11 (`0x0b`) |
  | 2 | 13 (`0x0d`) |
  | 3 | 14 (`0x0e`) |

  `emboard.conf` names three masks (`PowerMask`, `RecoverMask`, `BackupMask`);
  the exact physical button mapping to IDs 1-3 should be verified on the
  board.

- LEDs: `asleddrv.ko` (license `ASUSTOR`) binds the same `8086:2e67`
  config BAR (config offset `0x10`, aligned down), ioremaps 0x100 bytes and
  creates `/proc/asled`. It supports up to 8 LED descriptors with fields
  `Mode`, `Flag`, `Status`, `pActivity`, `HardwareType`, `GpioGroup`,
  `Gpio`, `ActivityMsecs`, `BlinkMsecs`, `VendorId`, `DeviceId`, `Port`;
  userspace writes `LED <n> <Field>=<value>` lines and reads back a
  human-readable status block. It implements blinking/activity with kernel
  timers over the CE5300 GPIO registers. `ledctrl` is the CLI wrapper
  (`-led_brightness`, `-hdd`, `-sata`, `-usbbox-status`, `-event`, `-reset`,
  etc.) and `emboardmand` drives it from `/usr/etc/emboard.conf`.
- Buzzer: `Hal_Buzzer_Set_Mode` writes `/proc/asbuzzer`. The `asbuzzer`
  module is only loaded by `S93emboardmand` for AS65xx models; the driver
  source is not in the 3.4.26 kernel tree (likely an out-of-tree ASUSTOR
  module). `buzzctrl` is the CLI (`-poweron`, `-poweroff`, `-shutdown`,
  `-reboot`, `-warning`, `-error`, etc.).
- `emboardmand` loads `/usr/etc/emboard.conf` (created from
  `/usr/builtin/etc.default/emboard.conf` and/or `/usr/etc/ecconf.xml` via
  `convertconf`), maintains `.emboard.status` / `.emboard.configure` shared
  memory and applies LED/fan/buzzer/button schedules. `ecctrl` is a small
  diagnostic wrapper; other daemons (`ledctrl`, `buzzctrl`, `lcmctrl`) are
  called by `emboardmand`, `stormand`, `nasmand` and libnasman.

### 2.8 AU6004T USB device (`au6004t.ko`)

`au6004t.ko` is a small vendor module that creates `/proc/au6004t/fan` and
`/proc/au6004t/led`. Writing a small decimal value to `/proc/au6004t/fan`
(0..2) or a value to `/proc/au6004t/led` (parsed as `quotient =
value / 10000`, accepted when quotient is 24..27) sends vendor USB control
transfers (`bmRequestType=0x40`, request `0x5a` for LED / `0x5b` for fan) to
a USB device with packed ID `0x3074174c` (`idVendor=0x174c`,
`idProduct=0x3074`). This is used by libndal for external ASUSTOR USB
expansion boxes/UBoxes (`/etc/.ubox%x`, `HDD_Ext_Standbymode`), not for the
internal NAS fan/LED path on CE5300. Keep it in mind only if supporting
external UBox hardware.

### 2.9 ASUSTOR kernel patches that matter for a modern kernel

The 3.4.26 tree contains these board/SoC drivers that are not in mainline
Alpine:

- `arch/x86/platform/ce4100` / `arch/x86/pci/intel_media_proc_gen3.c`
  (CE5300 platform setup, `intelce_get_soc_info`, PCI quirks), plus reboot,
  ACPI sleep and 8250 serial hooks;
- `drivers/gpio/intelce-gpio.c` + `ce5300-gpio.c`;
- `drivers/i2c/busses/i2c-pxa-pci.c`;
- `drivers/spi/ce5xx_spi_flash.c`;
- `drivers/watchdog/intelce_wdt.c`;
- `drivers/usb/host/etxhci*` (vendor xHCI fork);
- `drivers/char/iosf/*`, `drivers/pci/pci-intelce_pm.c`,
  `drivers/char/devmem.c` (CE5300 `/dev/mem` handling);
- e1000 PHY-mode patch (CE2600 only; CE5300 uses REAL_PHY).

The mainline `e1000`, generic `ahci`, `ehci-pci` and class-matching
`xhci-pci` drivers cover boot-critical storage/network/USB. GPIO/LED/buzzer,
I2C (fan/RTC) and SPI NOR need porting or userspace work if desired.

## 3. Storage, volumes and shared memory

### 3.1 Daemons and config files

| Component | Role / files |
|---|---|
| `nasmand` | creates NAS summary shared memories and system state; runs `fwupdate start`; syncs `/etc/nas.conf` |
| `stormand` | storage manager: disks, partitions, volumes, RAID, hotplug, USB/eSATA/SAS boxes, MyArchive; IPC `/var/run/storage.ipc` |
| `raidmand` | md array management (create/assemble/grow/migrate/sync); IPC `/var/run/raidmand.ipc` |
| `hostmand` | host name, network/host ID, time/NTP, system volume setup/mount; `/var/run/hostmand.pid` |
| `volmand` | per-volume keeper daemon: mount monitoring, inotify trash/snapshots/usage; `/volumeN` |
| `emboardmand` (`emboardmand`) | hardware/board daemon: LEDs, fan, buzzer, buttons, thermal/standby, disk doctor; `/var/run/emboardmand.pid` |
| `lcmd` | front-panel LCM daemon (`/dev/ttyS1` protocol); unused on AS-202TE |
| `confutil` | CLI for `/etc/nas.conf` and other INI-style config files: `-list`, `-get file tag key`, `-set file tag key value`, `-del file tag [key]` |

Static strings in `libnasman` / `libgeneral` show the main files:

- `/etc/nas.conf` (sections `[Basic]`, `[Disk]`, `[Volume]`, `[Network]`,
  `[LanN]`, `[SSHd]`, ...), `/etc/default/nas.conf` defaults;
- `/etc/default/.@extra.conf`;
- `/volume0/.@system/volstat.conf`, `/volume0/.@system/swapraid.uuid`;
- `/usr/etc/volume.conf`, `/volume0/usr/etc/volume.conf`;
- `/usr/etc/emboard.conf`, `/usr/etc/ecconf.xml`, `/usr/etc/energy.conf`,
  `/usr/etc/nightmode.conf`;
- `/volume1/.@plugins`, `/volume1/.@snapshots`, `/volume1/Public`,
  `/volume1/home`, `/volume1/.@uploads`, `/archiveN/.@snapshots`.

### 3.2 Disk/RAID/filesystem primitives

`libgeneral.so` implements a large storage layer and calls standard Linux
tools/protocols; this is good news for migrating data disks to Alpine:

- partition parsing/creation supports both MBR and GPT:
  `fdisk -ul`, `sgdisk -p/-Z/...`, `parted -s -m ...`; `Settle_Disk_Partition`
  builds an `sgdisk` command line from the partition property list;
- RAID management uses standard `mdadm` command lines and md superblocks
  (`/dev/md%d`, `mdadm --create/--assemble/--zero-superblock/-G/-D`, etc.);
  levels supported include linear/RAID0/1/5/6/10 and metadata operations;
- filesystem support includes ext2/ext3/ext4 and btrfs, plus exFAT/NTFS/HFS
  for external disks; mount/umount, `resize2fs`, `tune2fs`, `fsck.*`,
  `blkid`, `losetup`, `dmsetup`, swap files (`/volume1/.@system/.@swapfile`)
  and swap RAID (`/volume0/.@system/swapraid.uuid`), device-mapper/LUKS via
  `/usr/builtin/bin/cryptsetup`, and btrfs subvolumes/snapshots;
- path conventions:
  - system volume: `/dev/md0` mounted at `/volume0` (`/volume0/.@system`,
    `/volume0/usr/builtin`, `/volume0/usr/etc`, `/volume0/etc`);
  - data volumes: `/dev/md%d` mounted at `/volume%d` (typically
    `/volume1`, ...);
  - `/volume0/.@system/sharebase.loop` loop device for share metadata;
  - `/usr/local` and `/usr/builtin` overlays via bind mounts.
- `libnasman` functions like `Partition_Nas_Disk`,
  `Create_Nas_System_Volume`, `Create_Nas_Data_Volume`, `Create_Raid`,
  `Assemble_Raid`, `Mount_Raid`, `Probe_Nas_Volume_File_System` orchestrate
  these primitives.

Implication: we do **not** need to reimplement ADM's storage format to read
existing data disks. On Alpine we can use standard `mdadm` + `blkid` +
`mount` (or `btrfs`) to assemble/read them. The exact partition layout and
md metadata on the user's disks should be confirmed with read-only commands
from the ADM root shell (`cat /proc/mdstat`, `mdadm --detail /dev/md0`,
`fdisk -l` / `sgdisk -p`, `blkid`) before touching anything.

### 3.3 Shared memory and semaphores

- POSIX shared memory uses `/dev/shm/<name>` via `shm_open`/`mmap`
  (`Create_Share_Memory` uses `O_CREAT|O_RDWR`, mode `0744`). The
  `.nas.summary`/`.nas.diskstat`/`.nas.partstat` sizes and base offsets were
  first documented for an AS3104T by rgsilva (see credits above) and were
  re-checked here against the ADM 3.5.9 binaries.
- `nasmand` creates:
  - `.nas.summary` — `0x3a18` bytes (14872): `_T_NAS_PROP_`/`_T_NAS_STAT_`
    state (the firmware copies the property block at `+0x0c`; see
    `docs/RESEARCH-NOTES.md` and `docs/L2.md` for offsets);
  - `.nas.diskstat` — `0xee0` bytes (3808);
  - `.nas.partstat` — `0xff0` bytes (4080);
- `/dev/shm/HALINFO` — hardware info block (`0xdc` bytes) used by
  `Hal_Lookup_Hardware_Info`/`Hal_Create_Hardware_Info`.
- libndal hardware status shared memory names: `.emboard.status`,
  `.emboard.configure`; libnasman also uses `.nas.*` keys.
- Named semaphores (`sem_open`, files in `/dev/shm/sem.*`):
  `HALINFO_SEMAPHORE`, `AS_FW_UPDATE`, `fwupdate_*`,
  `HW_SEMAPHORE_I2C.%d`, `HW_SEMAPHORE_IT87XX`, `HW_SEMAPHORE_AU6004T`,
  `HW_SEMAPHORE_GPIO`, `HW_SEMAPHORE_PWM`, `HW_SEMAPHORE_THERMAL`,
  `HW_SEMAPHORE_PIC24UART`.

This is useful if we ever want to run ADM daemons under an LD_PRELOAD mock
for simulation, or inspect live state from the ADM shell (e.g.
`cat /dev/shm/.nas.summary | strings`).

## 4. Web interface and authentication

- Web server: `lighttpd` 1.4.29, document root `/usr/webman/`, CGI enabled
  for `.cgi`; config in `/usr/etc/lighttpd/lighttpd.conf` (generated from
  `/usr/etc.base/lighttpd/` plus `/usr/etc/lighttpd/setting.conf` and
  `websocket.conf`), run as root, `server.max-worker=16`.
- Front-end: ExtJS 5.0.1 under `/usr/webman/jslibs/ext-5.0.1`; initial
  setup wizard under `/usr/webman/initial/` (`initial.cgi`, `index.cgi`,
  `firmwarestatus.cgi`, `firmwareupdate.cgi`, `sysreset.cgi`); main portal
  at `/usr/builtin/webman/portal/` (`index.cgi` + `apis/*`).
- Portal CGI binaries link `libnasman.so`, `libcgi.so`, `libgeneral.so`,
  `libappcentral.so`, `libjson-c.so.2`; API modules cover accessControl,
  services, storageManager, fileExplorer, backupRestore, snapshot,
  appCentral, external devices, settings, taskmonitor, activityMonitor,
  information, helpCenter, etc.
- Authentication/session:
  - `/usr/builtin/webman/portal/apis/login.cgi` handles `login`, `logout`
    and `authenticate` actions, returns JSON with `success`, `account`,
    `sid`, `isadministrators`, `isAdminGroup`, device metadata (`osbit`,
    `chassis`, `model`, `serial`, `hostid`, `version`, `platform`,
    `lanport`, `sataport`, `satabay`, ...), and session/login logs.
  - Session/state helpers live in `libcgi.so` (`O_CGI_AGENT::Login_Session`,
    `Verify_Session`, `Revive_Session`, `Logout_Session`,
    `O_LOGIN_LOG`, `/var/run/login.log`, `/usr/etc/passport.conf`,
    `/etc/passwd`). Login failures can block an IP (`error_code 5501,
    "User IP has been blocked"`).
  - PAM config `/etc/pam.d/adm` includes `as-auth-no2step`/`as-auth`:
    `pam_unix.so` plus optional `pam_google_authenticator.so` for 2-step
    verification; `FU50ssh.sh` enables PAM/challenge-response in sshd.
  - Login page templates/backgrounds/themes come from
    `/usr/builtin/etc/login/login_template.conf` and `/usr/webman/...`;
    `FU99login_template` migrates old templates.
- Security note: this whole stack is EOL (lighttpd 1.4.29, PHP 5.6.30,
  OpenSSL 1.0.2n, old ExtJS/CGI). It is not part of the Alpine target; keep
  it only as documentation of what ADM exposed, and keep ADM off untrusted
  networks when booted for recovery.

## 5. Firmware update and recovery internals

- The `.img` format, MD5 rule, MFH format and `fwupdate` flow are already
  documented in `docs/L2.md` and simulated in `sim/tools/`.
- At boot `S11nasmand` runs `/usr/sbin/fwupdate start`; the update state
  lives in `/volume0/.@fwupdate` and downloaded images in
  `/volume0/.@system/images` (strings in `libnasman` and `firmwareupdate.cgi`).
  `firmwareupdate.cgi` downloads into `/volume1/asustor_firmware`, moves it
  to `/volume1/.@tmp/asustor_firmware`, calls `/usr/sbin/fwupdate`, and can
  reboot afterwards.
- `libmfh` accesses flash through `/proc/mtd_access`
  (`enable_mtd_access` / `disable_mtd_access`) and `/dev/mtd*`; functions
  `Mfh_Read_MTD`/`Mfh_Write_MTD` are used by `libnasman`/`fwupdate` for
  raw flash reads/writes. The MFH has no RSA signature (SHA-256 only).
- `rcS.raminitfs` checks `/etc/nas.conf [Basic] Lastversion` against
  `Version` and runs `FU??*` migration scripts; `rcOnce` cleans one-shot
  scripts. `bios_update_util system_defected` is called before services run;
  in the extracted rootfs that helper is absent (also reported by the boot
  log), and `/usr/builtin/etc/bios/` + `/usr/builtin/etc/bios/defects` are
  referenced by `libnhal`.
- `libnasman` contains recovery helpers: `/volume0/.@system/volstat.conf`
  tracking, `stormand` recovery logic copying `/mnt/booting/*.conf` and
  `S*` init scripts into `/etc/` and `/etc/init.d/` on boot, `rcR`/`rcReset`
  scripts, `/etc/safemode` checks, and `emboard.conf` recovery button mask.
  This suggests a USB-labeled-booting/recovery path can drop configs/init
  scripts into the system, but the exact trigger and format are still
  unverified on hardware. Do not rely on it as the only recovery path.
- Safety gate unchanged: do not write real SPI flash until a full 16 MB dump
  exists and recovery is proven; see `docs/serial-console/NEXT-STEPS.md`.

## 6. Alpine migration gap analysis

### Works or should work with current Alpine 3.25 x86 kernel/modules

- SATA AHCI (`ahci`/`libahci`/`libata`, generic class alias) -> internal
  data disks should be visible as `/dev/sd*`.
- Intel CE5300 GBE (`8086:2e6e`) -> mainline `e1000` supports it.
- USB EHCI (CE5300) needs the openHC 0014 patches (shipped in the CE image
  as patched `ehci-hcd`/`ehci-pci` modules; QEMU-validated, hardware
  pending); Etron xHCI (`1b6f:7023`/`7052`) class-matches `xhci-pci`, validate
  Etron quirks on hardware.
- USB storage + UAS -> `usb-storage`, `uas`.
- Standard mdadm RAID + ext4/btrfs/fat -> modules included in the validation
  image (`mdadm` package installed; ext4/vfat/btrfs + RAID modules).
- CPU temperature -> `msr` (`/dev/cpu/N/msr`) or `coretemp` hwmon; both
  modules now included in the Alpine image.

### Needs porting / validation on real hardware

- **I2C PXA controller (`8086:2e68`)**: out-of-tree ports exist in
  `drivers-ce/i2c/` and load in QEMU; hardware I2C bus numbering and the
  CE5300 `iwcr` quirk behavior still need validation on the board.
- **CE5300 GPIO (`8086:2e67`), watchdog, SPI flash, PWM**: out-of-tree ports
  exist in `drivers-ce/` and load/unload or bind test devices in QEMU;
  real-hardware paths (LEDs/buttons, watchdog, flash read-only probe, PWM
  channel mapping) remain to be validated.
- **Fan safety**: LM63 is the primary fan path through the ported I2C
  controller and `asustor-fan` loop; the CE5300 PWM pwmchip is loaded but not
  written automatically, and the AS-202TE fan channel is unverified. Because
  no fan path has run on the real board yet, test with thermal monitoring and
  be prepared to power off; do not leave the NAS unattended with an unverified
  fan path.
- **USB EHCI**: patched modules are embedded in the CE image and the stage-1
  bootstrap; validate the TDI `192e:0101` quirk on the board.
- **HDMI/SMD media stack**: proprietary; not part of the NAS OS target.

### Recommended read-only checks on the live ADM shell

Before any flash write, from the serial root console (read-only commands):

```sh
/usr/sbin/chknasmode
cat /proc/cmdline
cat /proc/cpuinfo
cat /proc/mdstat
mdadm --detail /dev/md0        # if md0 exists
cat /proc/partitions
blkid
ls -l /sys/bus/i2c/devices /sys/class/gpio
lspci -nn                      # if available; otherwise inspect /sys/bus/pci/devices
ls -l /dev/shm
```

Do not run `fwupdate`, `mkfs`, `mdadm --create`, or any flash write yet.

## 7. Reproducing this analysis offline

```bash
# official image -> extracted/initramfs_root, extracted/builtin_root, ...
scripts/prepare_sysroot.sh X86_3.5.9.RWM1.img

# inspect binaries/modules with the tools available on the host
readelf -sW extracted/initramfs_root/usr/lib/libnasman.so.0.0 | c++filt | less
strings -a -t x extracted/initramfs_root/usr/lib/libnhal.so.0.0 | grep -E 'Hal_|/proc|/dev'
objdump -d -M intel extracted/initramfs_root/usr/sbin/fwupdate | less
objdump -s -j .rodata.str1.1 extracted/initramfs_root/lib/modules/3.4.26/asleddrv.ko

# GPL kernel drivers/board code (use a local checkout, not committed here)
#   liwei/asustor-linux-3.4.26  or  liwei/asustor-kbl
#   relevant paths: drivers/gpio/intelce-gpio.c, drivers/gpio/ce5300-gpio.h,
#   drivers/i2c/busses/i2c-pxa-pci.c, drivers/spi/ce5xx_spi_flash.c,
#   drivers/net/ethernet/intel/e1000/e1000_main.c,
#   drivers/usb/host/etxhci*, arch/x86/pci/intel_media_proc_gen3.c
```

The decoded serial boot log is the best cross-check for what the real board
loads and which PCI addresses/IRQs are in use.
