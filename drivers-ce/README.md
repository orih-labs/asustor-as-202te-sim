# drivers-ce — GPL kernel drivers for the AS-202TE (Intel CE5315) hardware

Out-of-tree port targets for the Alpine `linux-lts` x86_32 kernel, copied
verbatim from the official ASUSTOR GPL kernel drop
(`asgpl` SourceForge, folder `ADM3.0.0`, file `GPL_linux-3.4.26.tar.bz2`,
2017) — the source tree of the exact kernel this NAS ships (3.4.26 i686).

Full analysis and port plan: `docs/ALPINE-HW-PORT.md`.

| Directory | Driver | Purpose |
|---|---|---|
| `i2c/` | `i2c-pxa` + `i2c-pxa-pci` | I2C controller (PCI `8086:2e68`, 4x, CE5300 fork with the `iwcr` workaround) — carries the LM63 fan controller (bus 2, `0x4c`) and the DS1307 RTC (bus 3, `0x68`) |
| `gpio/` | `intelce-gpio` | GPIO controller (PCI `8086:2e67`) — LEDs, buttons (GPIO 11/13/14) |
| `spi/` | `ce5xx_spi_flash` | SPI-NOR MTD device (16 MiB S25FL129P1) for flash access from Linux |
| `watchdog/` | `intelce_wdt` | Hardware watchdog |

Provenance: all files are GPL-2.0, copyright Intel Corporation / ASUSTOR
(upstream paths are listed in `docs/ALPINE-HW-PORT.md`). The newer ASUSTOR
GPL drops (ADM 4.3.3 kernel 5.13, ADM 5.1.3 kernel 6.6) no longer contain
these drivers (x86_64 Atom platforms), so this 3.4.26 drop is the only
published source for them.
