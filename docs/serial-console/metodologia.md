# Methodology — how the AS-202TE serial console was decoded

This document records **how each result was obtained**, with the raw capture
files (`captures/`) that survived each experiment run on 2026-12-29.

## 1. Physical chain

```
NAS Asustor AS-202TE (board serial header)
   |-- board TX ---> FT232RL RX (VID 0403 / PID 6001)
   |-- GND ---------> adapter GND
   `-- (VCC not connected)
FT232RL adapter -- USB --> Windows PC (COM4, FTDI VCP driver + ftd2xx.dll)
```

- Hardware: Intel Atom CE5315 (Evansport, i686), 1 GB DDR3, ADM 3.5.9.RWM1.
- No data transmitted to the NAS during any discovery step (read-only).

## 2. Discovery steps (files in `captures/`)

| # | Experiment | Setup | Result | File |
|---|---|---|---|---|
| 01 | Baud sweep (hw UART) idle | .NET SerialPort 115200->9600, 8N1, DTR/RTS off, read-only | 0 bytes at all rates (line only talks at boot) | `01_sweep-5bauds-idle-zero.out` |
| 02 | Boot @115200 (hw UART), 100 s | same | 120 bytes of garbage (30% printable) | `02_boot-115200-100s-120bytes-garbage.out` |
| 03 | Boot @115200 (hw UART), 60 s | same | **82 KB of random-looking garbage** (41% printable ≈ random 8-bit) | `03_boot-115200-60s-82KB-garbage.out` |
| 04 | 14-baud sweep (230400->9600) during boot | 8 s windows per baud | only tiny fragments; never text | `04_sweep-14bauds-boot-fragments.out` |
| 05 | 8-baud monitor for 6.5 min | loop 8 s/baud | 0 bytes (boot outside windows) | `05_monitor-8bauds-6.5min-zero.out` |
| 06 | Idle @115200 and 57600 | hw UART | 0 bytes | `06_uart-idle-115200-57600-zero.out` |
| 07 | D2XX enumeration | `FT_CreateDeviceInfoList` | 1 device, FT232R (id 04036001) | `07_d2xx-enum-ft232r.out` |
| 08 | **Bit-bang**: 3 Mbaud, 1 s | `FT_SetBitMode(mask 0x01, mode 1)`, TXD (D0) = 1, read D1 (RXD) | 262,144 samples/s; RXD pin = **0xFD** (RXD LOW with board on -> inverted idle) | `08_bitbang-3M-first-262k-samples-FD.out` |
| 09 | Idle transition test | bit-bang 3M | transitions only in short bursts (line quiet when idle) | `09_bitbang-ratetest-idle-transitions.out` |
| 10–12 | Effective rate calibration | bit-bang 3M/1.5M/6M/12M/2.5s | ceiling ~1.0 MB/s (USB full-speed); >3M rejected (r=7); no transitions in 2.5 s | `10`, `11`, `12` |
| 13 | 240 s boot at bit-bang 3M | effective rate 1.027 MSa/s | 7.6M transitions; histogram with 1–3 "sample" pulses (unreliable: **sample loss** over USB) | `13_bitbang-3M-240s-histogram.out` |
| 14 | 300 s boot at bit-bang 1M | rate 1.014 MSa/s | histogram dominated by 1–7 µs and bumps at 10–12/31–40 µs; decoding first 40 s gave no text | `14_bitbang-1M-300s-histogram-decode-40s.out` |
| 15 | 300 s boot at bit-bang 1M + waveform | same | idle: negative pulses ~2–3 µs at ~100 Hz (noise/interference); boot burst at 115–140 s | `15_bitbang-1M-300s-waveform-glitch2us.out` |
| 16 | 300 s boot at bit-bang 1M, peak waveform | same | RLE: ~11 µs pulses and multiples (2/3/4/5x) — **not** 115200 (8.68 µs); framing sweeps gave no text | `16_bitbang-1M-300s-peak-waveform-11us.out` |
| 17 | 300 s boot at bit-bang **800 kbaud** | uniform rate 807,374 Sa/s (no loss: below USB ceiling) | clean RLE: **7-sample** pulses and exact multiples => bit = 8.67 µs = **115200 baud**; format sweep => **8N1 INVERTED** -> text `[    0.000000] Initi` (kernel log!) | `17_bitbang-800k-300s-found-115200-inverted.out` |
| 18 | Full 300 s boot at bit-bang 800k | same + auto-calibrated k decoding | **k=6.90 samples/bit (~117 kbaud; FT232 clock offset), 33,902 valid frames, 33,890 readable (99.96%), 2,179 framing errors (glitches)**; text: CEFDK/BIOS -> RedBoot -> kernel 3.4.26 -> ADM 3.5.9.RWM1 | `18_bitbang-800k-300s-full-boot-decoded.out` |

**Root cause of the "garbage":** the console is 115200 8N1 with **inverted
polarity** (low idle, high start bit, logic 1 = low). The FT232 hardware UART
receiver expects a high idle => any serial terminal shows weird characters at
any baud rate.

## 3. Technical detail of the method that worked (RX)

1. Open the device via **D2XX** (`ftd2xx.dll`), `FT_Open(0)`.
2. `FT_SetBitMode(handle, 0x01, 0x01)` — async bit-bang; D0 (TXD) output,
   D1 (RXD) input.
3. `FT_SetBaudRate(handle, 800000)` — sampling rate becomes ~807.5 kSa/s
   (1 sample ≈ 1.238 µs). At 1 Mbaud+ the USB full-speed link (~1.03 MB/s)
   **drops samples** and distorts timing — hence 800 kbaud, not 1M/3M.
4. `FT_Read` loop (4096 bytes) accumulating transitions of D1 (sample index +
   level).
5. Software decoding: raw rising edges = logical start bits; sample the 8 data
   bits at `t0 + (1.5 + j)*k`; stop at `t0 + 9.5*k`; **logic level = inverted
   raw level**; sweep k 6.5–7.4 (best = 6.90) scoring by % common ASCII.

**Important:** the full transition set of the boot capture (experiment 18)
stayed **only in process memory** — what survived is the summary + decoded
text (`18_...out`) and the extracted log (`boot-log-3.5.9.RWM1.txt`). **There
is no `.raw.csv` for that session.** To generate a real raw file, with the
adapter reconnected, run:

```powershell
.\inverted-uart.ps1 capture 300 boot-raw    # writes boot-raw.raw.csv + boot-raw.decoded.txt
```

## 4. TX (sending keys) — how `inverted-uart.ps1` does it

In async bit-bang, each byte written via `FT_Write` leaves TXD as **one
sample** at the sampling clock. One 8N1 character = 10 bits × 7 samples = 70
bytes (start + 8 data bits LSB-first + stop + 1 idle), with inverted polarity
(`-IdleRaw 0` => logic 1 = level 0). The `terminal` loop decodes incrementally
with fixed k (6.90).

## 5. Sanitization of captures (before public push)

Full scan of the 22 files for sensitive data, executed on 2026-12-29.
Items found and **masked in place** (original values are not in any file in
this repository):

| Item | Where it appeared | Replacement |
|---|---|---|
| Board MAC address (eth0, e1000) | `boot-log-3.5.9.RWM1.txt`, `captures/18_...out` | `10:bf:48:XX:XX:XX` (OUI preserved) |
| ASUSTOR MD-UUID (install/volume) | same files | `XXXXXXXX:XXXXXXXX:XXXXXXXX:XXXXXXXX` |
| Local Windows username in path | `captures/06_...out` | `C:\Users\<user>\...` |

Verified false positives (not sensitive, kept): kernel log `SerialNumber:`
lines are PCI addresses of USB controllers (kernel boilerplate); there are no
IP addresses, passwords, tokens or keys in any file.

## 6. Inventory

```
docs/serial-console/
├── README.md                    # summary, usage and warnings
├── metodologia.md               # this document (English translation)
├── NEXT-STEPS.md                # safe read-only flash dump plan
├── boot-log-3.5.9.RWM1.txt      # full decoded boot log (34 KB)
└── captures/                    # raw records of the experiments (table above)
scripts/inverted-uart.ps1        # tool (capture / send / terminal)
```

## 7. Reproduce (summary)

1. Connect the FT232 adapter to COM4 and the 3 wires to the NAS header
   (RX<->TX, GND<->GND).
2. Close any program using COM4.
3. `.\inverted-uart.ps1 capture 300 <base>` and reboot the NAS during the
   capture.
4. The tool writes `.raw.csv` (transitions) and `.decoded.txt` (text) and
   prints the log.
