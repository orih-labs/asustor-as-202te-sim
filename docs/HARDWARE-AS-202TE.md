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
