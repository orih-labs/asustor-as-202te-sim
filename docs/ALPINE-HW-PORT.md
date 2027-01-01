# Alpine hardware port map for the AS-202TE utilities

Goal: fan control, RTC, buzzer, LEDs, buttons, watchdog and SPI-flash access
under the maintained Alpine 3.25 kernel (`linux-lts` 7.3.9, x86), replacing the
proprietary ADM 3.5.9 userspace (`nasmand`/`emboardmand`) with standard tools
plus a small set of ported GPL drivers.

Investigated 2027-01-01. Every claim below was verified against the official
ASUSTOR GPL kernel drop or against the ADM 3.5.9.RWM1 binaries extracted from
the official `.img`.

## 1. Source provenance

- ASUSTOR NAS GPL Source (`asgpl` on SourceForge), folder `ADM3.0.0` (2017):
  `GPL_linux-3.4.26.tar.bz2` — the official kernel source for the 3.4.26 i686
  CE-family kernel that the AS-202TE ships. Download:
  `https://sourceforge.net/projects/asgpl/files/ADM3.0.0/GPL_linux-3.4.26.tar.bz2/download`
- The kernel config shipped with the drop matches the firmware kernel
  (`linux-3.4.26-i386.config`, already used as the base of our bootstrap
  kernel config; see `docs/KERNEL-CONFIG-CHECKLIST.md`).
- The CE-specific drivers live **only** in this 3.4.26 drop. Verified: the
  newer drops (ADM 4.3.3 kernel 5.13, ADM 5.1.3 kernel 6.6, both x86_64 Atom
  platforms) contain **no** `intelce-*`/`ce5xx*`/`asled*` drivers at all.
  `i2c-pxa.c`/`i2c-pxa-pci.c` are mainline and kept being maintained, but the
  mainline `i2c-pxa-pci.c` now **requires a device-tree node** on the PCI
  device, which an x86 board does not have; ASUSTOR's 3.4.26 fork does not.

Copied into this repository under `drivers-ce/` (GPL-2.0, provenance kept in
the file headers; paths relative to the drop root `linux-3.4.26/`):

| In-repo file | Upstream path |
|---|---|
| `drivers-ce/i2c/i2c-pxa.c` | `drivers/i2c/busses/i2c-pxa.c` (ASUSTOR fork, 1468 lines) |
| `drivers-ce/i2c/i2c-pxa-pci.c` | `drivers/i2c/busses/i2c-pxa-pci.c` (ASUSTOR fork, 271 lines) |
| `drivers-ce/i2c/i2c-pxa.h` | `include/linux/i2c-pxa.h` |
| `drivers-ce/i2c/pxa-i2c.h` | `include/linux/i2c/pxa-i2c.h` |
| `drivers-ce/i2c/Kconfig` | `drivers/i2c/busses/Kconfig` (I2C_PXA / I2C_PXA_PCI entries) |
| `drivers-ce/gpio/intelce-gpio.c` + `.h` | `drivers/gpio/intelce-gpio.c/.h` |
| `drivers-ce/gpio/ce4100-gpio.h` … `ce2600-gpio.h` | `drivers/gpio/ce*_gpio.h` |
| `drivers-ce/spi/ce5xx_spi_flash.c` + `.h` | `drivers/spi/ce5xx_spi_flash.c/.h` |
| `drivers-ce/watchdog/intelce_wdt.c` | `drivers/watchdog/intelce_wdt.c` |

Key constants found in `arch/x86/include/asm/pci.h` of the drop:

```
INTELCE_GPIO_PCI_DEVICE_ID 0x2e67   (GPIO controller PCI device)
CE5300_SOC_DEVICE_ID       0x0C40   (host-bridge ID used to detect the SoC)
```

## 2. What the Alpine kernel already has

From the Alpine `linux-lts` config for this kernel (`lts.x86.config`,
aports `v3.25.1`, the arch of the CE5315 is x86_32):

```
CONFIG_SENSORS_LM63=m      (fan controller driver)
CONFIG_RTC_DRV_DS1307=m    (RTC driver)
CONFIG_INPUT_PCSPKR=m      (PC speaker beep input device)
CONFIG_SND_PCSP=m          (PC speaker as sound device)
```

Missing and to be built out-of-tree: `CONFIG_I2C_PXA` and
`CONFIG_I2C_PXA_PCI` (the I2C controller that carries both the LM63 and the
DS1307). Everything else is userspace.

## 3. Per-utility findings

### 3.1 Buzzer — standard PC speaker, works out of the box

The ADM userspace (`buzzctrl` -> `libndal` `Ndal_Buzzer_Set_Event` ->
`libnhal` `Hal_Buzzer_Set_Mode` -> `libcedarview.so`
`Intel_Milstead_Set_Buzzer` at `0x1640`) drives the buzzer with the **classic
PC speaker mechanism** on I/O ports:

```
out 0x43, al   ; PIT 8254 control register
out 0x42, al   ; PIT channel 2 counter (tone frequency)
in/out 0x61    ; NMI/speaker gate port (bit 0 = gate, bit 1 = speaker data)
```

Disassembly: `Intel_Milstead_Set_Buzzer` performs `ioperm()` then raw
`in`/`out` on those ports — no kernel driver involved.

Consequences for Alpine: with `CONFIG_INPUT_PCSPKR=m`, the `pcspkr` module
implements exactly this mechanism; the `beep` package produces tones with no
custom code at all. A `buzzctrl` replacement is a ~50-line C program calling
`ioperm`/`outb` if the input-device route is insufficient (e.g. to reproduce
the vendor's error/warning/shutdown beep patterns). The vendor call sites:
`libnasman` `Sound_Nas_Buzzer(int)` runs `/usr/sbin/buzzctrl -error|warning &`.

### 3.2 Fan — LM63 over I2C; the only kernel piece is the I2C controller

- The ADM path: `fanctrl -as70fan` (service `S15fan`) -> `libnhal`
  `Lm63_Set_Fan` -> `libgeneraldrv.so` `Lm63_Set_Fan` (`0x2420`), which opens
  `/dev/i2c-%d` and does plain `ioctl`s (`Init_I2C_Device`,
  `Read_I2C_Byte`) — pure **i2c-dev userspace**, no LM63 kernel driver.
  LM63 sits at I2C bus 2, address `0x4c` (from the ADM boot log).
- The I2C controller is 4x PCI `8086:2e68` devices (three BARs = three I2C
  controllers per device; CE5300 has 4). ASUSTOR's `i2c-pxa-pci.c` fork:
  - `CE5X00_PCI_I2C_DEVS 4` — creates one platform device (`ce4100-i2c`) per
    BAR for the CE5300 SoC id `0x0C40`;
  - sets `set_iwcr_flag = 1` when host-bridge revision >= 4 (the CE5300 iwcr
    register workaround, value `0x12` written by `i2c-pxa.c`);
  - module params: `pio_mode` (polling vs interrupt), `fast_mode`
    (standard vs fast I2C), `set_iwcr_flag`;
  - has no device-tree requirement on x86 (`CONFIG_OF` guarded).
- `intelce_get_soc_info(&id, &rev)` (called by the fork) is trivial — in the
  drop it is just a cached read of the host bridge `0:0.0` device ID
  (`0x0C40` for CE5300) and revision, taken in `arch/x86/pci/
  intel_media_proc_gen3.c` at boot. For the out-of-tree port we reimplement
  it inside the module with `pci_get_bus_and_slot(0, 0)` + config reads.

Port plan (as of 2027-01-01: **implemented and validated**):
1. `i2c-pxa.ko` + `i2c-pxa-pci.ko` build out-of-tree from `drivers-ce/i2c/`
   against the Alpine `linux-lts-dev` headers (kernel 7.3.11-0-lts, x86_32)
   with `scripts/build_ce_drivers.sh`; base is the v7.3.11 upstream source
   with the openHC patches applied (`openHC-0001-i2c-pxa-ce5300-dt.patch`:
   4 controllers, no device-tree requirement, optional clock;
   `openHC-0013-i2c-pxa-build-on-x86_64.patch`: widen Kconfig to X86) plus a
   `module_pci_driver`/`MODULE_LICENSE` fix (mainline builds it built-in).
   Both modules **load and unload on the real Alpine kernel in QEMU**
   (`scripts/test_ce_drivers_qemu.sh`, capture
   `28_ce-i2c-modules-PASS.log`; CI runs this via `.github/workflows/ci.yml`).
   The ASUSTOR 3.4 fork stays in `drivers-ce/i2c/reference-3.4-fork/` as the
   reference for the CE5300 `iwcr` quirk (below).
2. Device instantiation without device tree: once the bus exists on
   hardware, instantiate from userspace via the standard sysfs interface
   (`echo lm63 0x4c > /sys/bus/i2c/devices/i2c-2/new_device`, `echo ds1307
   0x68 > /sys/bus/i2c/devices/i2c-3/new_device`) — the packaged `lm63` and
   `rtc-ds1307` modules bind from there.
3. Open question for hardware validation: the ASUSTOR fork writes the CE5300
   `iwcr` workaround register (0x12, when host-bridge revision >= 4); the
   openHC 7.3 base does not include it. If `i2c-2` misbehaves on the board,
   port that quirk from `reference-3.4-fork/i2c-pxa.c` (search `set_iwcr`).

Fan-safety note: the LM63 has its own automatic modes; verify on hardware
what state the fan is in between CEFDK handoff and driver bind before running
the board unattended.

### 3.3 LEDs — GPIO controller driver available as GPL source

- ADM: `asleddrv.ko` (loaded at boot, exposes `/proc/asled`; LED state machine
  also visible via `/proc/asled`). Strings from the module show the per-LED
  model: `Mode`, `Flag`, `HardwareType`, `GpioGroup`, `Gpio`,
  `ActivityMsecs`, `BlinkMsecs` — i.e. every LED is just a GPIO with a blink
  pattern, driven by the GPIO controller.
- The GPIO controller is PCI `8086:2e67` and the driver source is in the GPL
  drop: `drivers/gpio/intelce-gpio.c` (332 lines) + per-SoC bank headers
  (`ce5300-gpio.h` etc.). It registers banked `gpio_chip`s (MMIO BARs +
  multi-function mux).
- Port plan: port `intelce-gpio.c` to the modern `gpio_chip` API (small), then:
  - buttons GPIO 11/13/14 become `gpio-keys`-style inputs (or polled);
  - LEDs become plain GPIOs; reproduce the `/proc/asled` interface with a
    small daemon so ADM-web-UI-style state names keep working if wanted.
- The LED-number -> (GpioGroup, Gpio) map was extracted by RE of
  `asleddrv.ko` (docs/ASLED-MAP.md): 8 LEDs, all active-low (Flag=1),
  LED0..7 = GPIO 27, 28, 25, 26, 29, 30, 31, 32. `tools/asled/asled-led.sh`
  drives them through the ported gpiochip.

### 3.4 Buttons — GPIO 11/13/14

Same controller as 3.3; the RE doc (`docs/ADM-REVERSE-ENGINEERING.md`)
records buttons on GPIO 11/13/14 via the `8086:2e67` device. After the
`intelce-gpio` port they can be exposed as standard input events.

### 3.5 Watchdog — `intelce_wdt.c` (GPL, 475 lines)

Port to the modern `watchdog_core` API. Fallback until then: `softdog`.

### 3.6 SPI flash access from Linux — `ce5xx_spi_flash.c` (GPL, 940 lines)

Provides the `ce5xx-spi-flash` MTD device (16 MiB S25FL129P1) used by
`fwupdate` from a running system. Port is optional: flash updates and
recovery remain possible through the CEFDK shell (see
`docs/RECOVERY-RUNBOOK.md`), and the bootstrap kernel already has the
equivalent support for dumping (stage-1 `dumpflash` mode).

### 3.7 SATA power management — standard, nothing to port

AHCI `00:0e.0` with standard libata: `hdparm -S` (spin-down timer),
`hdparm -B` (APM), `hd-idle` for idle-time spindown including USB, `sdparm`,
`smartd` monitoring, per-disk udev rules. RAID note: md must not keep the
disk busy (disable md bitmap updates / use `hd-idle` carefully with md raid1
write-intent bitmaps).

### 3.8 CPU/board temperature

`coretemp` (MSR `0x19c`) works already; the LM63 remote-diode channel gives a
second temperature source once the I2C bus is up.

## 4. ADM userspace hardware-access pattern (for reference)

The proprietary HAL for this platform ("Intel Milstead",
`libcedarview.so`) does **not** use kernel drivers for most hardware — it
uses raw I/O from userspace:

- `ioperm()` on a window then `in`/`out` (`Intel_Milstead_Set_Gpio` at
  `0x1000` — 32-bit GPIO register windows);
- CMOS/NVRAM scratch via ports `0x70`/`0x71` (`Rtc_Ram_Readb` at `0xe10`,
  `Rtc_Ram_Writeb` at `0xc70`) — the same "RTC RAM" the CEFDK uses for
  boot-state persistence (`blstate` etc.);
- PIT + gate for the buzzer (3.1).

This works on any Linux kernel with `CONFIG_X86_IO_PERMISSIONS` (default) and
means a final Alpine system can control the buzzer, CMOS boot-state and even
simple GPIO with zero kernel modifications. The kernel-driver route above is
still preferred for GPIO (clean API, interrupts), but the buzzer can ship as
pure userspace on day one.

## 5. Ordered port plan

1. `i2c-pxa` + `i2c-pxa-pci` out-of-tree modules -> fan + RTC unblocked
   (fan-safety critical, do first). **DONE, validated in QEMU**
   (`captures/28`).
2. Buzzer via `pcspkr`/`beep` (trivial) or a 50-line `ioperm` tool.
3. `intelce-gpio` port -> LEDs + buttons. **DONE, validated in QEMU**
   (`captures/32`): modern gpiolib port in `drivers-ce/gpio/` (CE5300
   banks only, no IRQ/PM; originals in `reference-3.4-fork/`). Next on
   this track: RE the `asleddrv.ko` LED->GPIO map and a small LED
   daemon; buttons via `gpio-keys-polled`.
4. `intelce_wdt` port. **DONE, validated in QEMU** (`captures/33`):
   modern watchdog_core port in `drivers-ce/watchdog/` (PCI `8086:094A`,
   62.5 MHz clock, unlock key 0x482e, 1..68 s).
5. `ce5xx_spi_flash` port. **DONE, validated in QEMU** (`captures/34`):
   modern spi_master transfer_one_message port in `drivers-ce/spi/`
   (PCI `8086:08A0`, legacy 1-bit/3-byte CSR mode, chip select 0 =
   S25FL129P1 registered for the m25p80/spi-nor stack). The
   memory-window (BAR1) fast path is not implemented - CSR reads only.
6. Replace `asleddrv` interface with a small daemon if ADM-style LED states
   are wanted; extract the LED->GPIO map from `asleddrv.ko` by RE.
