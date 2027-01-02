# Kernel-config port checklist (official ASUSTOR 3.4.26 i386 config)

Reference for the two kernel workstreams in this project:

1. **stage-1 bootstrap parity** (`kbl_defconfig` + `bootstrap/kbl_recovery.config`
   in `liwei/asustor-kbl` Linux 3.4.26);
2. **modern-kernel port** (Alpine 3.25 x86 / mainline 7.3.x) for the
   AS-202TE board support.

Primary source of truth for what ASUSTOR itself enables:

- **ASUSTOR NAS GPL Source (`asgpl`)** — official GPL kernel sources and
  configs, https://sourceforge.net/projects/asgpl/
  (`ADM3.0.0/GPL_linux-3.4.26.tar.bz2` + `linux-3.4.26-i386.config`; later
  folders for ADM 3.5.x/4.x/5.x). The config is part of the GPL-2.0 kernel
  sources; see `docs/PRIOR-ART.md` for the full credit list.
- ASUSTOR Developer Corner toolchains/guides:
  https://developer.asustor.com/tools
- ASUSTOR forum notes on using the published config for module builds:
  https://talk.asustor.com/t/asustors-adm-6-6-x-kernel-config-stuck-getting-a-custom-driver-to-load-on-fs6706t/45323

## Reproducing the comparison

```bash
curl -fsSL -o /tmp/asustor-3.4.26-i386.config \
  'https://sourceforge.net/projects/asgpl/files/ADM3.0.0/linux-3.4.26-i386.config/download'
python3 - <<'PY'
import re
def load(p):
    return {m[0]: m[1] for line in open(p, encoding='utf-8', errors='replace')
            for m in [re.match(r'CONFIG_([A-Z0-9_]+)=(y|m)', line.strip())] if m}
off = load('/tmp/asustor-3.4.26-i386.config')
kbl = load('third_party/asustor-kbl/arch/x86/configs/kbl_defconfig')
for k, v in sorted(off.items()):
    if kbl.get(k) != v:
        print(f'{k}: official={v} kbl_defconfig={kbl.get(k)}')
PY
```

## Hardware-relevant options in the official config

| Feature | Official 3.4.26 symbol | Bootstrap stage-1 | Alpine 3.25 x86 (modloop) | Modern-kernel status |
|---|---|---|---|---|
| Etron USB3 host | `USB_ETRON_HCD` (m), `USB_ETRON_HUB` (y), `USB_ETRON_UAS` (m) | built-in (`y`, `kbl_defconfig` + UAS via recovery config) | `xhci-pci.ko` (class alias `0c0330`), `uas.ko` | mainline binds by class; Etron quirks TBD on hardware |
| CE5300 USB2 (EHCI) | `USB_XHCI_HCD` (y), EHCI core + `USB_EHCI_TT_NEWSCHED`, `GEN3_USB` (y) | EHCI/UHCI enabled + CE5300 quirk patch (kbl) | stock `ehci-pci.ko` lacks quirks; CE image uses patched `ehci-hcd`/`ehci-pci` pair | LKML patches "Skip SBRN and port-wake reads" + "Set has_hostpc" (openHC 0014) applied out-of-tree and to stage-1; hardware pending |
| GBE `8086:2e6e` | `E1000` (y) + `E1000E` (y) | `E1000=y` | `e1000.ko` (alias `2E6E`) | mainline supports; ASUSTOR "Real Phy Mode" patch is CE2600-only |
| SATA AHCI | `ATA=y`, `SCSI=y`, `BLK_DEV_SD=y`, `SATA_AHCI=y`, `SATA_PMP=y` | via `kbl_recovery.config` | `ahci.ko`/`libahci.ko`/`libata.ko` (generic class alias) | mainline AHCI, generic class match |
| MD/RAID | `MD=y`, `BLK_DEV_MD=y`, `MD_AUTODETECT=y`, RAID0/1/10/456 (y), linear (y) | via `kbl_recovery.config` | `md-mod` built-in + `raid*.ko` | standard mdadm-compatible |
| SPI-NOR flash | `MTD=y` + `MTD_CHAR/BLKDEVS/BLOCK` + `MTD_M25P80=y` + `SPI_CE5XX_SPI_FLASH=y` (driver `ce5xx-spi-flash`) | via `kbl_recovery.config` | stock module absent; out-of-tree `ce5xx_sflash` port built by `scripts/build_ce_drivers.sh` | ASUSTOR driver ported (`drivers-ce/spi/`), QEMU load test pass; hardware read pending |
| PXA I2C (`8086:2e68`) | `I2C_PXA_PCI=y` (+ `I2C_CHARDEV=y`, `I2C_BOARDINFO=y`) | not needed pre-kexec | stock module absent; out-of-tree `i2c-pxa` + `i2c-pxa-pci` built by `scripts/build_ce_drivers.sh` | openHC 7.3 patches ported (`drivers-ce/i2c/`); needed for LM63 fan + DS1307 RTC; hardware bus numbering pending |
| CE5300 GPIO (`8086:2e67`) | `GPIO_INTELCE=y` (banks 0..127, sysfs gpiochip) | not needed pre-kexec | stock module absent; out-of-tree `intelce_gpio` port (`drivers-ce/gpio/`) | ported to modern gpiolib, QEMU load/bind pass; LEDs/buttons hardware pending |
| CE5300 PWM (`8086:089f`) | vendor `pwm-ce5300` via `/dev/mem` (not mainline) | not needed pre-kexec | `CONFIG_PWM=y`; driver absent | openHC port `drivers-ce/pwm/pwm-ce5300.c` built/tested; AS-202TE fan channel unverified, no automatic writes |
| CPU temperature | via `msr`/coretemp path (`X86_MCE_INTEL=y`) | n/a | `msr.ko`, `coretemp.ko` (included in our image) | mainline works (MSR `0x19c` per ADM RE) |
| Watchdog | `intelce_wdt` driver exists in the 3.4.26 tree but is **not enabled** in the official i386 config | not enabled | stock module absent; out-of-tree `intelce_wdt` port (`drivers-ce/watchdog/`) | QEMU load pass; optional, not needed for basic NAS operation |
| Serial console | `SERIAL_8250_PCI=y`, `SERIAL_8250_PNP=y` | enabled | built-in `8250` | standard |
| ext4 attributes | `EXT4_FS_XATTR/POSIX_ACL/SECURITY=y` | via `kbl_recovery.config` | standard ext4 | standard |

## Bootstrap parity decisions

- `kbl_defconfig` already covers boot-critical USB/storage (`USB_ETRON_HCD=y`,
  EHCI/UHCI, usb-storage, ext4/vfat) and `KEXEC=y` (an ASUSTOR-kbl addition
  not present in the official config).
- `bootstrap/kbl_recovery.config` intentionally adds only the
  **recovery/inspection** subset of the official config (SPI-NOR/MTD, AHCI +
  SCSI disk, MD/RAID, ext4 attrs, Etron UAS) so stage-1 can dump flash and
  inspect internal arrays read-only **before** kexec. It deliberately does
  **not** add I2C/GPIO/watchdog (not needed pre-kexec, keeps the 1.9 MB
  bzImage well inside the 2.48 MB flash kernel slot).
- The official config also enables unrelated SoC media options (SMD/GEN3 USB,
  sound, RT2x00 USB WiFi, iscsi, USBIP, spidev/`SPI_CE5XX_SPI_SLAVE=m`,
  USB gadget/printers, etc.); those belong to the full ADM kernel and are
  not carried into the bootstrap.

## Modern-kernel port checklist (Alpine x86 / mainline 7.3.x)

Order matters (fan safety first):

1. **`i2c-pxa-pci`** — port/enable so `lm63` (fan, `i2c-2` @ `0x4c`) and
   `rtc-ds1307` (bus 3 @ `0x68`) bind. Sources: `drivers/i2c/busses/
   i2c-pxa-pci.c` in `liwei/asustor-linux-3.4.26` (GPL-2.0); openHC patches
   as modern reference. Validate with `i2cdetect` and a fan duty sweep
   under supervision.
2. **CE5300 GPIO** (`8086:2e67`) — port `intelce-gpio`/`ce5300-gpio` or use
   the userspace `/dev/mem` register map from `libce5300drv` RE (bank
   registers documented in `docs/ADM-REVERSE-ENGINEERING.md` §2.7).
3. **LEDs** — reimplement `asleddrv` (`/proc/asled` semantics) over the
   GPIO port above, or drive `gpio-sodaville`-style sysfs/chardev if the
   port lands mainline. Buttons: GPIO 11/13/14 (verify on board).
4. **SPI-NOR** (`ce5xx-spi-flash`) — only needed for Linux-side flash
   access (dump/backup); the ADM-shell dump path or an external SPI
   programmer covers recovery meanwhile.
5. Optional: `intelce_wdt` port; HDMI/display via openHC/`powervr_sgx` work.

Alpine module availability was verified against the 3.25.1 `modloop-lts`
(`e1000.ko` with the `2E6E` alias, `xhci-pci.ko` class alias, `ahci.ko`,
`lm63.ko`, `rtc-ds1307.ko`, `i2c-dev.ko`, `msr.ko`, `coretemp.ko`, no
`i2c-pxa-pci`/GPIO/`ce5xx` modules). See `docs/ADM-REVERSE-ENGINEERING.md`
§6 for the migration gap table.
