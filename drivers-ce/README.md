# drivers-ce — GPL kernel drivers for the AS-202TE (Intel CE5315) hardware

Out-of-tree port targets for the Alpine `linux-lts` x86_32 kernel, copied
verbatim from the official ASUSTOR GPL kernel drop
(`asgpl` SourceForge, folder `ADM3.0.0`, file `GPL_linux-3.4.26.tar.bz2`,
2017) — the source tree of the exact kernel this NAS ships (3.4.26 i686).

Full analysis and port plan: `docs/ALPINE-HW-PORT.md`.

drivers-ce/i2c/ carries the **ported, buildable** port (base: Linux
`v7.3.11`, with openHC patches `0001`/`0013` applied — see the patch files
and the provenance notes in each source; `i2c-pxa-pci.c` additionally got
`module_pci_driver` + `MODULE_LICENSE` because mainline builds it
built-in only). The unported ASUSTOR 3.4.26 fork is kept for reference in
`drivers-ce/i2c/reference-3.4-fork/`. Build:
`scripts/build_ce_drivers.sh` (validated: both modules load and unload on
the real Alpine `7.3.11-0-lts` kernel in QEMU —
`docs/serial-console/captures/28_ce-i2c-modules-PASS.log`).

| Directory | Driver | Purpose |
|---|---|---|
| `i2c/` | `i2c-pxa` + `i2c-pxa-pci` (ported) | I2C controller (PCI `8086:2e68`, 4 controllers) — carries the LM63 fan controller (bus 2, `0x4c`) and the DS1307 RTC (bus 3, `0x68`) |
| `gpio/` | `intelce-gpio` | GPIO controller (PCI `8086:2e67`) — LEDs, buttons (GPIO 11/13/14) |
| `spi/` | `ce5xx_spi_flash` | SPI-NOR MTD device (16 MiB S25FL129P1) for flash access from Linux |
| `watchdog/` | `intelce_wdt` | Hardware watchdog |
| `pwm/` | `pwm-ce5300` (openHC port) | CE5300 4-channel PWM controller (`8086:089f`) exposed as a pwmchip; fan fallback/hardware-check path, AS-202TE channel mapping unverified, no automatic writes |
| `ehci/` | openHC 0014 EHCI patches | `ehci-pci`/`ehci-hcd` CE5300 (`192e:0101`, rev >= 6) quirks applied to Linux `v7.3.11` at build time (skip SBRN/port-wake reads that shadow a BAR; `has_hostpc` + `has_usbmode_ex`) |

`scripts/build_ce_drivers.sh` builds the six CE modules into
`out/ce-drivers/` and the CE5300-patched EHCI pair into `out/ce-ehci/`.
`CE_MODULES=1 scripts/build_alpine_usb.sh` embeds all of them in the
initramfs/rootfs module tree (the patched `ehci-hcd.ko`/`ehci-pci.ko`
replace Alpine's stock modules, which report `USB 0.0 started` on this
hardware).

Provenance: the ASUSTOR-derived drivers are GPL-2.0, copyright Intel
Corporation / ASUSTOR (upstream paths are listed in `docs/ALPINE-HW-PORT.md`).
The newer ASUSTOR GPL drops (ADM 4.3.3 kernel 5.13, ADM 5.1.3 kernel 6.6) no
longer contain these drivers (x86_64 Atom platforms), so this 3.4.26 drop is
the only published source for them. `drivers-ce/pwm/pwm-ce5300.c` and the
`drivers-ce/ehci/` patches are from openHC (Joseph Telaak, GPL-2.0), ported
to the Alpine `7.3.11-0-lts` kernel and tested offline in QEMU. The stage-1
bootstrap (`bootstrap/patches/kbl-ce5300-ehci.patch`) carries the same EHCI
fixes in the 3.4.26 kbl kernel.
