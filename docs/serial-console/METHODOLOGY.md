# Methodology — how the AS-202TE serial console was decoded

This document records **how each result was obtained**, along with the raw records
(`captures/`) that survived each experiment performed on 2026-12-29.

## 1. Physical chain

```
ASUSTOR AS-202TE NAS (board serial header)
   ├── board TX ────────► RX pin of the FT232RL adapter (VID 0403 / PID 6001)
   ├── GND ─────────────► adapter GND
   └── (VCC not connected)
FT232RL adapter ── USB ──► Windows PC (COM4, FTDI VCP driver + ftd2xx.dll)
```

- Hardware: Intel Atom CE5315 (Evansport, i686), 1 GB DDR3, ADM 3.5.9.RWM1.
- No data was transmitted to the NAS during any discovery step (read-only).

## 2. Discovery steps (files under `captures/`)

| # | Experiment | Configuration | Result | File |
|---|---|---|---|---|
| 01 | Baud sweep (HW UART) at idle | .NET SerialPort 115200→9600, 8N1, DTR/RTS off, read-only | 0 bytes on all (line only speaks during boot) | `01_sweep-5bauds-idle-zero.out` |
| 02 | Boot @115200 (HW UART), 100 s | idem | 120 bytes of garbage (30% printable) | `02_boot-115200-100s-120bytes-garbage.out` |
| 03 | Boot @115200 (HW UART), 60 s | idem | **82 KB of random-looking garbage** (41% printable ≈ uniform 8-bit) | `03_boot-115200-60s-82KB-garbage.out` |
| 04 | 14-baud sweep (230400→9600) during boot | 8 s window per baud | only tiny fragments; never text | `04_sweep-14bauds-boot-fragments.out` |
| 05 | 8-baud monitor for 6.5 min | 8 s/baud loop | 0 bytes (boot outside the windows) | `05_monitor-8bauds-6.5min-zero.out` |
| 06 | Idle @115200 and 57600 | HW UART | 0 bytes | `06_uart-idle-115200-57600-zero.out` |
| 07 | D2XX enumeration | `FT_CreateDeviceInfoList` | 1 device, FT232R (id 04036001) | `07_d2xx-enum-ft232r.out` |
| 08 | **Bit-bang**: 3 Mbaud, 1 s | `FT_SetBitMode(mask 0x01, mode 1)`, TXD (D0) driven 1, reading D1 (RXD) | 262k samples/s; RXD bit = **0xFD** (RXD reads LOW with board powered → inverted idle) | `08_bitbang-3M-first-262k-samples-FD.out` |
| 09 | Idle transition test | bit-bang 3M | transitions only in short bursts (line silent when idle) | `09_bitbang-ratetest-idle-transitions.out` |
| 10–12 | Effective rate calibration | bit-bang 3M/1.5M/6M/12M/2.5 s | ceiling ~1.0 MB/s (USB full-speed); >3 M rejected (r=7); 2.5 s with no transitions | `10`, `11`, `12` |
| 13 | Boot, 240 s, bit-bang 3M | effective rate 1.027 MSa/s | 7.6 M transitions; histogram with 1–3-"sample" pulses (unreliable: **USB sample drops**) | `13_bitbang-3M-240s-histogram.out` |
| 14 | Boot, 300 s, bit-bang 1M | rate 1.014 MSa/s | histogram dominated by 1–7 µs pulses with bumps at 10–12/31–40 µs; decoding limited to the first 40 s gave no text | `14_bitbang-1M-300s-histogram-decode-40s.out` |
| 15 | Boot, 300 s, bit-bang 1M + waveform | idem | idle: negative ~2–3 µs pulses at ~100 Hz (noise/coupling); boot burst at 115–140 s | `15_bitbang-1M-300s-waveform-glitch2us.out` |
| 16 | Boot, 300 s, bit-bang 1M, peak waveform | idem | RLE: pulses of ~11 µs and multiples (2/3/4/5×) — did **not** match 115200 (8.68 µs); framing sweeps gave no text | `16_bitbang-1M-300s-peak-waveform-11us.out` |
| 17 | Boot, 300 s, bit-bang **800 kbaud** | uniform rate 807,374 Sa/s (no drops: below the USB ceiling) | clean RLE: pulses of **7 samples** and exact multiples ⇒ bit = 8.67 µs = **115200 baud**; format sweep ⇒ **8N1 INVERTED** → text `[    0.000000] Initi` (kernel log!) | `17_bitbang-800k-300s-found-115200-inverted.out` |
| 18 | Full boot, 300 s, bit-bang 800k | idem + decoding with k auto-calibration | **k=6.90 samples/bit (≈117 kbaud; deviation = FT232 clock), 33,902 valid frames, 33,890 readable (99.96%), 2,179 framing errors (glitches)**; text: CEFDK/BIOS → RedBoot → kernel 3.4.26 → ADM 3.5.9.RWM1 | `18_bitbang-800k-300s-full-boot-decoded.out` |

**Root cause of the "garbage":** at the connection point used in session 1, the console
(115200 8N1) came out with **inverted polarity** (low idle, high start bit, logical 1 = low).
The FT232 hardware UART receiver expects a high idle ⇒ any serial terminal shows garbage
at any baud. In session 2 (section 8) it was found that **another connection point delivers
the same console with normal polarity** — see section 8.

## 3. Technical detail of the working method (RX)

1. Open the device via **D2XX** (`ftd2xx.dll`), `FT_Open(0)`.
2. `FT_SetBitMode(handle, 0x01, 0x01)` — async bit-bang; D0 (TXD) output, D1 (RXD) input.
3. `FT_SetBaudRate(handle, 800000)` — sampling rate settles at ~807.5 kSa/s
   (1 sample ≈ 1.238 µs). At 1 Mbaud+ the full-speed USB (~1.03 MB/s) **drops samples**
   and distorts timing — hence 800 kbaud, not 1 M/3 M.
4. `FT_Read` loop (4096 bytes) accumulating D1 transitions (sample index + level).
5. Software decoding: raw rising edges = logical start bits (inverted variant); 8 data
   bits sampled at `t0 + (1.5 + j)·k`; stop at `t0 + 9.5·k`; **logical level = inverted raw
   level**; k swept 6.5–7.4 (best = 6.90), scored by % of common ASCII.

**Important:** the full transition set of the session-1 boot capture (experiment 18) lived
**only in process memory** — what survived is the summary + decoded text (`18_...out`) and
the extracted log (`boot-log-3.5.9.RWM1.txt`). **There is no .raw.csv from that session.**
To produce a real raw file (adapter connected), run:

```powershell
.\inverted-uart.ps1 capture 300 boot-raw    # writes boot-raw.raw.csv + boot-raw.decoded.txt
```

## 4. TX (sending keystrokes) — how `inverted-uart.ps1` does it

In async bit-bang, every byte written via `FT_Write` leaves the TXD pin as **one sample**
at the sampling clock. One 8N1 character = 10 bits × 7 samples = 70 bytes (start + 8 data
LSB-first + stop + 1 idle), with the polarity of the connection point (`-IdleRaw 0` =
inverted; `-IdleRaw 1` = normal). The `terminal` loop decodes incrementally with the
calibrated k.

## 5. Sample sanitization (before the public push)

Full scan of all files for sensitive data, performed 2026-12-29 (two rounds: session 1
and session 2). Items found and **masked in place** (the original values exist in no file
of this repository):

| Item | Where | Replacement |
|---|---|---|
| Board MAC address (eth0, e1000) | `boot-log-3.5.9.RWM1.txt`, `captures/18_...out`, `boot2.decoded.txt`, `boot-verify.decoded.txt` | `10:bf:48:XX:XX:XX` (OUI kept) |
| ASUSTOR MD-UUID (install/volume) | same files | `XXXXXXXX:XXXXXXXX:XXXXXXXX:XXXXXXXX` |
| Local PC username in a Windows path | `captures/06_...out` | `C:\Users\<user>\...` |

Verified false positives (not sensitive, kept): kernel log `SerialNumber:` lines are PCI
addresses of the USB controllers (kernel boilerplate); official ASUSTOR build strings
(`root@asustor-sw1-daily-build-35`, `/asustor/branch3_5_2022_08_22`); no IP addresses,
passwords, tokens or keys in any file.

**`.raw.csv` files are NOT published**: the raw signal contains the MAC and MD-UUID
encoded in the bits themselves — impossible to sanitize without destroying the evidence.
They stay on the author's local disk only.

## 6. Inventory

```
asustor-as202te/
├── README.md                    # overview, usage and warnings
├── METHODOLOGY.md               # this document (English)
├── metodologia.md               # pt-BR version (kept as working reference)
├── boot-log-3.5.9.RWM1.txt      # decoded boot log (session 1, inverted point)
├── boot2.decoded.txt            # 2 full boots decoded (session 2, normal point) — sanitized
├── boot2.raw.csv                # session-2 raw transitions — LOCAL, do not publish
├── boot-verify.raw.csv/.txt     # session-2 diagnostic capture — LOCAL, do not publish
├── inverted-uart.ps1            # tool v2 (capture / send / terminal, auto polarity)
└── captures/                    # raw experiment records (see table above)
```

## 7. Reproduction (summary)

1. Connect the FT232 adapter on COM4 and the 3 wires to the NAS header (adapter RX↔board
   TX, GND↔GND).
2. Close any program using COM4.
3. `.\inverted-uart.ps1 capture 300 <base>` and reboot the NAS during the capture.
4. The tool writes `.raw.csv` (transitions) and `.decoded.txt` (text) and prints the log.

## 8. Session 2 — TX pin identification and the TWO connection points

After re-wiring, the goal was to re-identify which header pin is the TX.

### 8.1 A multimeter does not work
Multimeter measurement after boot: **all pins except GND sit at ~3.3 V** (high idle).
Since the board's RX pin (an input) floats high and TX also rests at 3.3 V, a multimeter
**cannot tell TX from RX** on this header.

### 8.2 The decisive method: the boot data burst
- 8 s probe at bit-bang 800 kbaud on the pin wired to the adapter RX: **100% high,
  0 transitions** (silent idle — not conclusive).
- 5-minute capture during a reboot: the pin wired to the adapter RX delivered the boot
  burst with a **gap structure identical** to the reference log (2.0 s / 2.7 s / 13.2 s /
  5.0 s — the `bootflash` phase, etc.) ⇒ **this pin is the board TX**. An RX pin (input,
  floating) would stay silent.

### 8.3 The session-1 "inverted" finding (later reinterpreted)

| Session | Wiring state | Decode |
|---|---|---|
| Session 1 | **likely miswired** (user's own assessment afterwards; wiring not recorded) | inverted decoding: 33,902 frames, 99.96% readable |
| Session 2 | verified crossover: adapter RX ↔ pin 3 (board TX), adapter TX ↔ pin 1 (board RX), GND ↔ pin 2 | normal decoding: 48,068 frames, **100.0%** readable |

The session-1 captures decoded the full console with INVERTED polarity. At the time this
led to a "two connection points with different polarities" hypothesis (console tapped
before/after an inverting stage). **That hypothesis is now withdrawn**: the user assessed
that the session-1 wiring was wrong, and the verified session-2 wiring decodes NORMAL at
100%. The session-1 inverted records (`captures/01..18_*.out`, `boot-log-3.5.9.RWM1.txt`)
remain as historical evidence of the debugging path — the boot log content itself is
still valid (same console, same text).

If an inverted console signal ever reappears on **verified** wiring, revisit this: it
would indicate a second (inverted) tap of the console trace (the SoC exposes ttyS0/1/2,
and a buffer/transistor stage is plausible). Until then, the canonical facts are the
session-2 ones: pin 3 = board TX, normal polarity; pin 1 = board RX; crossover wiring.

**Session-2 diagnostic detail (kept for the record):** the first capture with the re-wired
setup decoded poorly (39.5%, wrong k) because the decoder only tested the inverted polarity.
Offline re-analysis of the `.raw.csv` showed clean pulses (multiples of ~7 samples) and the
**normal** decoding at 100% on valid frames (~19% of frames lost to framing errors from USB
sample drops). This led to tool v2.

### 8.4 Tool v2 (`inverted-uart.ps1`)
- **Auto polarity detection** (tests inverted and normal, picks the best score);
- `FT_SetUSBParameters(65536, 65536)` → sample loss dropped from ~19–34% to **0.5%**
  (236 errors over 48,068 frames);
- Session-2 reference capture (`boot2`): **two full boots decoded** (poweroff → AC_BOOT →
  CEFDK/BIOS → RedBoot → kernel 3.4.26 → ADM 3.5.9.RWM1 → poweroff → boot again),
  48,185 chars, pol=normal, k=6.89 (≈117 kbaud; deviation = FT232 clock).
  File: `boot2.decoded.txt` (sanitized) — published copy under `captures/19_...`.

### 8.5 Serial header pinout (per docs/board-pinout.svg orientation)

Serial header, 4 pins, viewed in the orientation of `docs/board-pinout.svg`,
counted **from the RAM side toward the front/case** (matches the order reported
for other ASUSTOR models):

| Pin | Function | Idle voltage (NAS on) | Boot behavior |
|---|---|---|---|
| 1 | **RX** (board UART input) | ~3.3 V (floats high) | silent (listens) |
| 2 | **GND** | 0 V | — |
| 3 | **TX** (board UART output, console) | ~3.3 V | the boot data burst (decodes the full boot log) |
| 4 | **VCC** (~3.3 V) | ~3.3 V | do not connect to the adapter |

Verified wiring: adapter RX ↔ pin 3 (board TX), adapter TX ↔ pin 1 (board RX),
GND ↔ pin 2. A multimeter cannot tell pin 1 from pin 3 at rest (both ~3.3 V);
the identifier is the boot data burst (§8.2).

**Open question (resolved as likely miswiring):** the session-1 "inverted polarity"
finding is now attributed to the (unrecorded, likely wrong) session-1 wiring — see §8.3.
Session-2 facts are canonical: pin 3 = board TX (console, NORMAL polarity), pin 1 =
board RX. If an inverted console signal ever reappears on verified wiring, revisit §8.3.

### 8.6 The bit-bang TX is 2x SLOW — and the plain-UART terminal solution (`uart-terminal.ps1`)

Symptom: in the interactive shell, typed letters reached the board garbled
(the echo came back as `.` — non-ASCII bytes).

**Echo test (definitive):** we sent `x` (0x78) via poke every 1 s and captured the
return CSV. The board echoed **0xF6/0xFE** — exactly what a 115200 receiver reads from
a waveform transmitted at **half speed (~57600)**. Conclusion: in the FT232R async
bit-bang mode, the **write path runs at ~half the configured sampling rate** — so the
software TX (7 samples/bit) goes out 2x slow. (Software RX is unaffected: sampling and
decoding remain correct.)

**Solution adopted:** at the **normal-polarity** connection point the console is a plain
UART — the tool **`uart-terminal.ps1`** talks through the **COM4 at 115200 8N1 via the
VCP driver (FT232 hardware UART)**: TX with correct timing, RX decoded by hardware.
Field-validated: clean echo in the CEFDK shell, immediate typing.

`inverted-uart.ps1` remains the tool for the **inverted** point and for raw captures
(CSV + software decoding). Fixing the bit-bang TX (3/4-sample bits via Bresenham) is a
future improvement, in case transmitting through the inverted point is ever needed.

## 9. The CEFDK/BIOS shell — command inventory (from `help`)

`uart-terminal.ps1` + reboot + Enter at the CEFDK prompt lands in the **CEFDK/BIOS
shell** (prompt `shell>`, ASUSTOR BIOS v0.28). The `help` output lists the commands
below (verbatim inventory committed as evidence).

### 9.1 Read-only / inspection (safe)
- `help`, `exit` — stop the shell (returns to the auto-boot flow... note: exiting the
  shell does not reboot; the auto script was already bypassed — reboot to get back to ADM).
- `mmap` — system memory map.
- `mfh` — manage/inspect the Master Flash Header (no args → usage).
- `spi_flash` — SPI flash auxiliary shell (no args → usage; `rd` reads to RAM).
- `md5` / `sha` — checksum helpers (great to verify dumps).
- `ord2` / `ord4` — memory read (2/4 bytes).
- `pci2/pci4`, `port2/port4`, `iosf`, `mdio`, `i2c` — bus/register inspection.
- `lspci`, `strap`, `mmap`, `svmem` (SV memory test), `ata-map`, `gpio`, `as_sata`,
  `cache`, `8051` — inspection/diagnostic tools.

### 9.2 Load & boot (read-only w.r.t. flash — THE opportunity)
- **`ymodem`** — *receive a file over serial using YMODEM* → we can upload data to RAM
  (e.g., a custom kernel/initramfs) through the console itself, without touching flash.
- **`ramdisk`** — set ramdisk start address and length.
- **`bootlinux "<kernel cmd line>"`** — boot Linux from flash with a CUSTOM kernel
  command line. Combined with `ymodem` + `ramdisk`, this opens a path to boot a custom
  kernel/initramfs **without writing anything to flash** (fully reversible: a reboot
  returns to the stock flow).
- `bootata`, `bootflash`, `bootkernel` — boot paths from ATA/flash.
- `script` — switch the automatic shell script on/off.

### 9.3 DANGEROUS (never run without a verified backup/plan)
- `spi_flash` write/erase subcommands, `mfh` write/erase subcommands,
  `fconfig -i`-style reinitialization, `settings` writes, `8051` firmware updates,
  `as_sata` low-level ops, `cache` manipulation.

### 9.4 Next steps (dump plan, read-only)
1. Explore usages: run `spi_flash`, `mfh`, `md5`, `sha`, `ord2` with no arguments to get
   their usage screens (safe).
2. Small validation dump: read a small region and echo it back over the console.
3. Priority regions (unique data, small): MFH at 0x80000, autoscript, sysparam,
   8051 FW, fconfig/RedBoot area. Kernel (`0x170aae`, ~2.6 MB) and initramfs
   (`0x3ed1de`, ~12.6 MB) are already inside the official `X64_G1_3.5.9.RWM1.img`
   (downloadable) — verify by checksum instead of dumping.
