# ASUSTOR AS-202TE — serial console (auto polarity detection)

Findings and tooling to access the serial console (ttyS0) of the Asustor AS-202TE
through COM4 (FTDI FT232 USB-serial adapter) on this PC.

## What was discovered

- The board console is **UART 115200 8N1, no flow control**.
- **The header has two connection points that carry the same console with different
  polarities** (likely before/after an inverting stage on the trace):
  - **Point A (session 1): INVERTED signal** — start bit = high, logical 1 = low,
    inter-frame "idle" low;
  - **Point B (session 2): NORMAL signal** — start bit = low, logical 1 = high,
    idle = 3.3 V.
- At rest **all pins (except GND) sit at ~3.3 V** — a multimeter cannot tell TX from RX.
  The TX identifier is the **boot data burst** (see `METHODOLOGY.md` §8).
- That is why the FT232's normal UART mode shows only garbage at the inverted point
  (and a regular terminal only works when wired at the normal point).
- The decoded signal starts with the Linux kernel log:
  `[    0.000000] Initializing cgroup subsys cpuset ...` → confirms it is the console.
- Wiring: adapter **RX → pin 3 (board TX)**, adapter **TX → pin 1 (board RX)**, GND →
  pin 2. Header pinout (per `../board-pinout.svg`, counted from the RAM side toward the
  front): **1 = RX, 2 = GND, 3 = TX, 4 = VCC (~3.3 V, do not connect)**. At rest all
  non-GND pins sit at ~3.3 V — a multimeter cannot tell TX from RX; the identifier is
  the boot data burst. Tool v2 detects the polarity automatically.

## Boot flow observed (summary; full log in `boot-log-3.5.9.RWM1.txt` / `boot2.decoded.txt`)

1. **CEFDK/BIOS v0.28** (Intel Consumer Electronics Firmware Dev Kit, build 04/08/13),
   Atom CE5310 @1.2 GHz (4 threads), 1 GB DDR3-1600, boots from SPI-NOR (16 MB, S25FL129P1).
   Messages `Press 'Enter' within 2 seconds...` / `Hit a key to start the shell...`
   → there is an interactive shell before the OS.
2. **RedBoot 1.0023** (Platform: Intel Evansport I386, AS-3XX series) with a `shell>`
   prompt and `spi_flash rd` / `bootflash` commands. The auto script loads the kernel
   (base 0x200000, ~2.6 MB) and initramfs (base 0x2000000, ~12.6 MB) from SPI flash.
3. **Linux 3.4.26** (build 22/08/2022, ADM 3.5.9.RWM1), cmdline:
   `console=ttyS0,115200 ramdisk_size=16384 init=/init memmap=exactmap memmap=128K@128K memmap=711M@1M vmalloc=586M bootdev=flash ...`
4. ADM services come up and the console prints `Please press Enter to activate this
   console.` → interactive busybox shell on ttyS0.

Firmware on flash confirmed: **ADM 3.5.9.RWM1** (last official build for this model;
the ADM 3.5 line was discontinued on 2022-09-01 — no newer firmware exists).

## Tool: `inverted-uart.ps1`

Requirements: Windows, FTDI D2XX driver (`C:\Windows\System32\ftd2xx.dll`, installed
with the VCP driver), COM4 free (close PuTTY/terminals first).

```powershell
# capture N seconds and decode (writes <OutBase>.raw.csv and <OutBase>.decoded.txt)
.\inverted-uart.ps1 capture 300 boot1

# send text (e.g. Enter) and read the response for 3 s
.\inverted-uart.ps1 send -Text "`r" -WaitAfter 3

# interactive terminal (Ctrl+C exits; writes a log if SessionLog is given)
.\inverted-uart.ps1 terminal -SessionLog session.txt
```

Useful parameters:
- Polarity and k are **auto-detected** (the tool tests inverted and normal and picks the
  best score). To force: `-Pol 1` (inverted) / `-Pol 0` (normal) and `-K 6.90`.
- `-IdleRaw 1` (default): raw level of the adapter's TXD (D0) pin at rest = high
  (safe for the board's RX pin).

### How it works (no extra hardware)

- **RX**: FT232R bit-bang mode at 800 kbaud ⇒ ~807.5 kSa/s uniform; the loop samples the
  RXD pin (D1), reconstructs the waveform and decodes 8N1 in software (testing both
  polarities), resynchronizing at every start bit. `FT_SetUSBParameters(65536)` reduces
  sample loss to ~0.5%.
- **TX**: in async bit-bang, every byte written via `FT_Write` leaves the TXD pin (D0) as
  **one sample** at the sampling clock. One 8N1 character = 10 bits × 7 samples = 70
  bytes per character (start + 8 data LSB-first + stop + 1 idle), with the polarity of
  the connection point (`-IdleRaw 0` = inverted; `-IdleRaw 1` = normal).
- "Off-the-shelf" alternative (if you prefer a standard terminal): at the inverted point,
  invert the signal in hardware (NPN transistor + 2 resistors, a 74HC14/74HC04 gate) or
  use a USB-RS232 adapter (MAX3232); at the normal point, any terminal at 115200 8N1 works.

## Warnings / safety

- This script **only reads** from the board and sends keyboard characters; it **does not
  write flash**. Be careful when interacting with the RedBoot/CEFDK shells during boot:
  write commands (`fconfig`, `spi_flash wr`, etc.) can brick the device if misused.
- To enter the bootloader shell on purpose: open the `terminal`, reboot the NAS and press
  Enter when `Hit a key...` (CEFDK) appears — or let it pass to watch the normal boot.
- Earlier reference captures live in the shell output folders of the session; the full
  reference logs are `boot-log-3.5.9.RWM1.txt` and `boot2.decoded.txt`.
- **`.raw.csv` files are not published**: the raw signal contains the device MAC and
  MD-UUID encoded in the bits (see `METHODOLOGY.md` §5).
