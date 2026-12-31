# Board notes (user photos)

- Board silkscreen: `MB,AS-30XT,V1.5` / `P/N:08D1-L0401001-150`.
- Visible Samsung K4B2G1646Q DDR3 chips; SoC under heatsink; HDMI, RJ45, USB,
  SATA, CR2032 battery, buzzer.
- Along the bottom edge (photos 1/2), side by side:
  - **J1**: black 2x4 header (8 pins), no function silkscreen;
  - **CON3**: white 4-pin connector next to J1;
  - **CON8**: footprint of 4 unpopulated pads, to the left.
- Initial user measurements on J1 (2x4): only one GND pin by continuity; with
  the NAS powered on no pin shows a full 3.3 V (~3.1 V max).
- On ASUSTOR boards, the serial console is usually a **4-pin header** (e.g.
  AS604T `J6`, approximate pinout `TX,GND,RX,VCC`, 3.3 V TTL; AS5304T
  `SIO UART` 4 pins), often unlabelled. Therefore **it is not guaranteed that
  the console is on the 2x4 J1**: CON3 (4 pins) was an alternative candidate
  to measure, but it could be a fan connector (5/12 V risk) or something else
  — measure voltages with a multimeter before connecting the adapter.
- Never connect the adapter VCC; use 3.3 V FT232; start with RX+GND only, one
  pin at a time, 115200 8N1.

## Correction (confirmed by user)

- **CON3 is the front-panel connector**, not UART. Discard CON3 as a serial
  console candidate.
- The UART/console candidate remains **J1 (2x4, 8 pins)**, still without a
  published pinout; CON8 (4-pad footprint) and other board headers remain
  alternative candidates if J1 shows no console traffic at boot.

## Additional candidate observed in a photo (2026-12-29)

- On the top edge of the board (new photo), near the heatsink, there is an
  **unlabelled black 4-pin male header**, next to a white 4-pin connector
  (likely fan) and rows of unpopulated holes.
- Given its appearance (unlabelled 4-pin male header, ASUSTOR debug UART
  pattern; compare AS604T `J6` ~`TX,GND,RX,VCC`), it is a strong candidate for
  the serial console (`ttyS0`, 3.3 V TTL, 115200 8N1). Measure first:
  continuity to GND, voltages on the 4 pins with NAS powered on; discard if
  5 V/12 V is present; then read-only capture with the FT232 RX at 3.3 V.

## Update (2026-12-30): serial console fully decoded

- The console was successfully decoded on the board's serial header (see
  `docs/serial-console/`). The signal is **UART 115200 8N1 with inverted
  polarity** (idle low, start bit high, logic 1 = low). Therefore a standard
  FT232 UART sees garbage at every baud rate.
- Solution without extra hardware: FT232R async bit-bang at 800 kbaud (RX
  sampled at ~807.5 kSa/s) with software 8N1 inverted decoding; the same
  script implements TX as 70-sample frames on TXD.
- Decoded boot chain: CEFDK/BIOS v0.28 (build 04/08/13) -> RedBoot 1.0023 ->
  Linux 3.4.26 -> ADM 3.5.9.RWM1 -> interactive root console prompt
  (`Please press Enter to activate this console.`). The full log is in
  `docs/serial-console/boot-log-3.5.9.RWM1.txt`.
- Still pending: confirm the TX path on the live board and record the exact
  header pin numbering used; do not start bridging/rewiring based only on
  guesses.


## Controller / driver map from ADM 3.5.9 reverse engineering

See `docs/ADM-REVERSE-ENGINEERING.md` for full details and evidence.

- CPU: boot log reports `Intel(R) Atom(TM) CPU CE5310 @ 1.20GHz`, 4 logical
  CPUs, SoC stepping D0 (CE5300/Evansport family).
- SATA: 2-port AHCI controller at `0000:00:0e.0` (3 Gbps), mainline `ahci`.
- Ethernet: CE5300/CE4100 GBE `8086:2e6e` at `01:0c.0`, mainline `e1000`
  supports this PCI ID; ASUSTOR's "Real Phy Mode" message is from their
  CE2600 PHY patch and CE5300 is always REAL_PHY.
- USB: CE5300 EHCI `01:0d.0/.1/.2` plus Etron xHCI `1b6f:7023` (EJ168) /
  `1b6f:7052` (EJ188) at `03:00.0`.
- SPI flash: Spansion `S25FL129P1` 16 MiB on vendor `ce5xx-spi-flash`
  `0000:01:17.0`.
- I2C: 4x PXA I2C adapters (`8086:2e68`); DS1307 RTC on bus 3 at `0x68`;
  LM63 fan controller on bus 2 at `0x4c`; CPU temperature from MSR `0x19c`
  (`/dev/msr0..3`).
- GPIO: CE5300 GPIO controller `8086:2e67` (4 banks x 32 GPIO); buttons read
  GPIO 11/13/14; LEDs via `asleddrv` (`/proc/asled`) + CE5300 GPIO.
- SDIO/eMMC: the SoC has an SDIO host controller (PCI `01:1b.00`, IRQ link
  `LMMC`/37) but it is **unbonded — no SD slot on the board**: no mmc/sdio/sdhci
  in `dmesg`, `/sys/class/mmc_host/` empty (user-verified 2026-12-31). The
  bootloader reports `eMMC not in service` — this board boots from SPI-NOR
  (S25FL129P1 16 MiB) instead of eMMC (SoC capability unused, like the PCIe x1
  root port `00:1c.0`).
- Buzzer: `/proc/asbuzzer` (`asbuzzer` module only loaded on AS65xx models);
  AU6004T USB box driver (`/proc/au6004t/{fan,led}`) targets a USB device
  `174c:3074`, likely external ASUSTOR USB expansion boxes.

## Board pin-location diagram (SVG)

`docs/board-pinout.svg` (v3) — photo-matched schematic/layout map of the
board in English, **not to scale**, built from the 2026-12-31 board-only
photo (including zoomed crops around the heatsink), user confirmations, and
ADM reverse engineering. See the photo observations section below for the
full callout list (①–⑫).

The physical pin numbering of the serial header is still not recorded —
capture it during the TX test per `docs/serial-console/NEXT-STEPS.md` and
update the SVG + this file.

## Photo observations (2026-12-31, board-only, portrait)

Board photographed without the case (portrait orientation). Silkscreen
`MB.AS-30XT.V1.5` / `P/N:0801-L0401001-150` (`1433 E171522`, `94V-0 CF M-5`)
visible **rotated 180°** in the photo (earlier notes transcribed the P/N as
`08D1-L0401001-150`; verify directly on the board if needed). What is
visible and confirmed:

- **Top-left**: black cylindrical **buzzer** (`③`); `2R2` and `1R5` SMD
  inductors near the top power stage.
- **Top-right tab**:
  - **gold-finger edge connector (`①`)** — **confirmed**: connects to the
    **front panel board**;
  - vertical **CR2032** RTC battery holder (`②`, DS1307 on `i2c-3 @ 0x68`);
  - `CapXon 1000µF 6.3V` electrolytic capacitor.
- **Near the processor (directly above the SoC heatsink, below/left of the
  mid `2R2` inductor)**:
    - **black horizontal 4-pin male header (`④`)** — **serial console
    (`ttyS0`)**, **CONFIRMED**: 115200 8N1 **normal polarity** (start bit low,
    idle 3.3 V TTL), full boot decodes at 100%. Pin order (counted from the RAM
    side toward the front): **1=RX, 2=GND, 3=TX, 4=VCC (~3.3 V — do not
    connect)**. Verified wiring: adapter RX↔pin 3, adapter TX↔pin 1, GND↔pin 2.
    Interactive terminal: `scripts/uart-terminal.ps1` (plain COM4 115200 8N1);
    raw captures: `scripts/inverted-uart.ps1` (FT232 bit-bang, software decode).
- **Centre**: silver finned **SoC heatsink (`⑦`)** (Intel Atom CE5310 under
  it) with two white plastic push-pin standoffs on the diagonal corners.
- **Left side**: **4× Samsung `K4B2G1646Q` DDR3-1600** chips (`⑧`, 1 GB
  total) arranged in two angled parallel pairs; silkscreen text between
  the pairs.
- **Right-side header cluster (`⑤`, `⑥`, `⑩`)**:
  - **`J1` (black 2×4, 8-pin male header)** — 1 GND pin confirmed by
    continuity; function unconfirmed (measure before connecting);
  - **white 2×4 (8-pin) keyed connector** (below `J1`, `⑤`) — **confirmed**:
    connects to the **front-panel LEDs / lights**, on a **separate board
    from `①`**;
  - **`CON8` (`⑥`)** — unpopulated 2×2 (4-pad) footprint clearly labelled
    just below the `CapXon 180µF 25V` capacitor;
  - **two vertical 2-column rows of large solder pads** (below `CON8`) —
    likely back-side connector pins;
    - **brown/reddish 4-pin right-angle header (`⑩`)** — lower-right edge,
    **CONFIRMED: fan header** (user-verified on the board). Likely wired to the
    **LM63 fan controller** (I2C bus 2 @ `0x4c`) seen in the boot log/ADM RE;
    pin functions (GND/+12V/tach/PWM order) still to be measured — CAREFUL:
    the fan rail may carry 12 V.
- **Lower-right of heatsink**: **`EtronTech EJ188H`** USB 3.0 xHCI IC
  (`⑨`, `1b6f:7052` at `03:00.0`).
- **Bottom-centre**: one long black slot (`⑪`) — **CONFIRMED: interconnect to
  the 2-bay drive backplane (rear panel)** (user-verified). Matches the 2x SATA
  ports of AHCI `0000:00:0e.0` plus drive power. **Verified NOT PCIe**: both the CEFDK `lspci` and the
  Linux sysfs (`/sys/bus/pci/devices/`) show bus 02 empty — no device behind
  the `00:1c.0` root port (see `docs/serial-console/captures/20_lspci-cefdk-shell.txt`).
- **Bottom edge I/O (`⑫`, left→right)**: **RJ45 Gigabit LAN** (rectangular
  shielded housing — protruding grey material visible in the photo is tape,
  not part of the connector), **HDMI**, **USB 3.0 Type-A**, **DC / Audio**
  jack.
- **SATA ×2** (AHCI `0000:00:0e.0`) and **SPI flash `S25FL129P1`** (16 MiB)
  are not visible from this angle.

`docs/board-pinout.svg` (v3) matches this layout in English with
non-overlapping components and numbered callouts ①–⑫.

![Board pin-location diagram (v3)](board-pinout.svg)
