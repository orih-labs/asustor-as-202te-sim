# Asustor AS-202TE — inverted serial console

Findings and tool for accessing the serial console (`ttyS0`) of the Asustor
AS-202TE through COM4 (FTDI FT232 USB-serial adapter) on this PC.

## What was discovered

- The board console is **UART 115200 8N1, no flow control**, with **INVERTED
  polarity** relative to standard TTL: the line idles **LOW**, the start bit is
  **HIGH**, and logic 1 is LOW.
- For that reason the FT232 normal UART mode (and any serial terminal) shows
  only garbage at any baud rate: the hardware receiver expects a high idle.
- The decoded signal starts with the Linux kernel log:
  `[    0.000000] Initializing cgroup subsys cpuset ...` — confirming it is
  the console.
- Wiring used (probably already correct): adapter **RX -> board TX pin**,
  adapter **GND -> board GND** (3 wires; VCC not connected).
  Likely cause of inversion: the header passes through an inverting
  buffer/transceiver, or it is RS-232 (multimeter measured idle ~0 V = inverted
  TTL; negative voltage = RS-232).

## Observed boot flow (summary; full log in `boot-log-3.5.9.RWM1.txt`)

1. **CEFDK/BIOS v0.28** (Intel Consumer Electronics Firmware Development Kit,
   build 04/08/13), Atom CE5310 @1.2 GHz (4 threads), 1 GB DDR3-1600, SPI-NOR
   boot (16 MB, S25FL129P1). Messages `Press 'Enter' within 2 seconds...` /
   `Hit a key to start the shell...` -> there is an interactive shell before
   the OS.
2. **RedBoot 1.0023** (Platform: Intel Evansport I386, AS-3XX series) with a
   `shell>` shell and commands `spi_flash rd` / `bootflash`. The auto script
   reads kernel (flash `0x170aae`, ~2.6 MB) and initramfs (flash `0x3ed1de`,
   ~12.6 MB) from SPI flash.
3. **Linux 3.4.26** (build 22/08/2022, ADM 3.5.9.RWM1), cmdline:
   `console=ttyS0,115200 ramdisk_size=16384 init=/init memmap=exactmap memmap=128K@128K memmap=711M@1M vmalloc=586M bootdev=flash ...`
   (the boot log shows `console=ttyS0,115200` and the full line).
4. ADM services start and the console shows
   `Please press Enter to activate this console.`
   -> interactive BusyBox shell on ttyS0.

Firmware in flash confirmed: **ADM 3.5.9.RWM1** (last official version for
this model; ADM 3.5 line EOL on 2022-09-01 — no newer firmware exists).

## Tool: `inverted-uart.ps1`

Requirements: Windows, FTDI D2XX driver (`C:\Windows\System32\ftd2xx.dll`,
installed with the VCP driver), COM4 free (close PuTTY/terminals first).

```powershell
# capture N seconds and decode (writes <OutBase>.raw.csv and <OutBase>.decoded.txt)
..\..\scripts\inverted-uart.ps1 capture 300 boot1

# send text (e.g. Enter) and read the response for 3 s
..\..\scripts\inverted-uart.ps1 send -Text "`r" -WaitAfter 3

# interactive terminal (Ctrl+C exits; writes log if SessionLog is given)
..\..\scripts\inverted-uart.ps1 terminal -SessionLog session.txt
```

Useful parameters:
- `-IdleRaw 0` (default): raw level of logic 1 = low (inverted protocol).
  If the board ever behaves as normal TTL, use `-IdleRaw 1`.
- `-K 6.90`: force samples/bit (auto ~6.90 in practice). `-K 0` = auto-calibrate
  (capture).

### How it works (no extra hardware)

- **RX**: FT232R bit-bang mode at 800 kbaud => ~807.5 kSa/s uniformly; the
  loop samples RXD (D1), reconstructs the waveform and decodes 8N1 inverted in
  software, resynchronizing on every start bit.
- **TX**: in async bit-bang, each byte written via `FT_Write` leaves TXD (D0)
  as **one sample** at the sampling clock. One 8N1 character = 10 bits x 7
  samples = 70 bytes per character (start + 8 data bits LSB-first + stop +
  1 idle), with inverted polarity.
- "Standard" alternative (for a normal terminal tool): invert the signal in
  hardware (NPN transistor + 2 resistors, 74HC14/74HC04 gate) or, if the level
  is bipolar RS-232, use a USB-RS232 adapter (MAX3232). For bidirectional
  serial both directions need the correct idle/polarity.

## Warnings / safety

- This script **only reads** from the board and sends keyboard characters; it
  **does not write flash**. Be careful when interacting with the
  RedBoot/CEFDK shell during boot: write commands (`fconfig`, `spi_flash wr`,
  etc.) can brick the device if executed incorrectly.
- To enter the bootloader shell intentionally: open `terminal`, reboot the NAS
  and press Enter when `Hit a key...` (CEFDK) appears — or let it continue to
  see the normal boot.
- Previous reference captures (test window) are in the shell output folders;
  the full reference log is `boot-log-3.5.9.RWM1.txt`.
