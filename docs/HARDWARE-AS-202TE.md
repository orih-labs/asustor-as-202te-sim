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
- Buzzer: `/proc/asbuzzer` (`asbuzzer` module only loaded on AS65xx models);
  AU6004T USB box driver (`/proc/au6004t/{fan,led}`) targets a USB device
  `174c:3074`, likely external ASUSTOR USB expansion boxes.

## Board pin-location diagram (SVG)

`docs/board-pinout.svg` — schematic pin/connector map of the board, **not to
scale**, built from the photo notes above plus the ADM reverse engineering:

- **Upper edge**: the unlabelled 4-pin male **serial console header**
  (RX decode confirmed; board TX/GND wired, board RX pending, 4th pin
  "do not connect") and the white 4-pin **fan connector** (likely; LM63
  fan controller on i2c-2 @ 0x4c per ADM RE — do not connect without
  measuring).
- **Lower edge**: **J1** (2x4 header, function unconfirmed, one GND pin
  measured), **CON3** (confirmed front-panel connector, NOT the UART),
  **CON8** (unpopulated 4-pad footprint, alternative UART/debug candidate).
- Other landmarks for orientation: SoC heatsink (Atom CE5310), DDR3, HDMI,
  LAN (e1000), USB, SATA 1/2, CR2032 battery, buzzer, front panel
  (power button/LEDs; buttons read on SoC GPIO 11/13/14 per ADM RE).

The physical pin numbering of the serial header is still not recorded —
capture it during the TX test per `docs/serial-console/NEXT-STEPS.md` and
update the SVG + this file.

## Photo observations (2026-12-31, board-only, portrait)

Board photographed without the case (portrait orientation). Silkscreen
`MB,AS-30XT,V1.5` / `P/N:08D1-L0401001-150` visible **rotated 180°** in the
photo (matches the earlier P/N record). What is visible:

- **Top-left**: black cylindrical **buzzer**; two large electrolytic caps
  (Rubycon-style) near the top edge.
- **Centre-right**: silver **SoC heatsink** (Atom CE5310 under it) with a
  white plastic standoff at its lower-left corner.
- **Left side**: two **Samsung K4B2G1646Q DDR3** chips; silkscreen text
  left-centre.
- **Right side (header cluster)** — this is where the connectors of interest
  live in this orientation:
  - **black 4-pin male header** → serial console (the one already decoded;
    board TX/GND wired, board RX pending, 4th pin likely 3.3 V / NC);
  - **white 4-pin connector** → likely the **fan** header (LM63 @ i2c-2
    0x4c per ADM RE) — **do not connect** without measuring;
  - **two long 2-row pin headers** → unidentified; candidates for the
    earlier "J1 2x4" / panel / debug notes — identify by measurement.
- **Bottom-centre**: one long black slot (mSATA/PCIe-style edge connector?)
  — purpose unconfirmed.
- **Bottom edge I/O (left→right)**: RJ45 LAN, HDMI, USB-A, DC/power jack.
- **Top-right**: gold-finger **edge connector** (purpose unconfirmed).
- A **separate small PCB** at the top of the photo (likely the power board,
  with the DC-side caps) is not part of this mapping.
- **SATA ×2** (AHCI `0000:0e.0` per the boot log) is not visible at this
  angle — locate on the board later.

Reconciliation with earlier notes: "top/bottom edges" in the earlier notes
are photo-relative. With this orientation the header cluster is on the
**right** edge and the I/O on the **bottom** edge. The white 4-pin connector
near the heatsink is the fan candidate — do not confuse it with CON3
(front-panel, previously confirmed as NOT the UART); CON3 is not clearly
identified in this photo.

To version the photo itself, save the original JPEG as
`docs/photos/board-top-2026-12-31.jpg` (nothing is committed until it is
actually added).

`docs/board-pinout.svg` (v2) was redrawn to match this layout: numbered
badges ①–⑤ point at the serial header, fan candidate, unidentified 2-row
headers, the long black slot and the bottom-edge I/O.
