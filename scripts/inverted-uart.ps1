# SPDX-License-Identifier: GPL-2.0-or-later
#requires -Version 5.1
<#
.SYNOPSIS
  ASUSTOR AS-202TE serial console via FT232R (COM) in bit-bang mode, with
  automatic polarity detection (normal or inverted connection point).

.DESCRIPTION
  The NAS ttyS0 console is UART 115200 8N1. Measurements on this board show
  the header carries the same console at two connection points:
    - point "A": INVERTED signal (start bit = HIGH, logic 1 = LOW)
    - point "B": NORMAL signal   (start bit = LOW,  logic 1 = HIGH)
  The FT232 normal UART mode cannot decode the inverted point, so this script:
    - RX: samples the RXD pin in bit-bang mode at 800 kbaud (~807.5 kSa/s
          uniformly) and decodes in software, testing BOTH polarities and the
          bit time (k ~6.7-7.0 samples/bit).
    - TX: writes a precomputed buffer to TXD (D0); in async bit-bang each
          written byte leaves as 1 sample at the sampling clock, so
          1 character = 10 bits x 7 samples = 70 bytes.

  Modes:
    capture <seconds> <OutBase>              capture and decode (.raw.csv/.decoded.txt)
    send    [-Text "cmd"] [-WaitAfter 3]     send text and decode the reply
    terminal                                 interactive (Ctrl+C to exit)

.EXAMPLE
  .\inverted-uart.ps1 capture 300 boot1
  .\inverted-uart.ps1 send -Text "`r" -WaitAfter 3
  .\inverted-uart.ps1 terminal
  .\inverted-uart.ps1 capture 30 rxtest -Pol 1   # force inverted RX decode
  .\inverted-uart.ps1 capture 30 rxtest -RxIdleRaw 1   # legacy alias: normal-polarity RX
#>
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [ValidateSet('capture', 'send', 'terminal', 'poke')]
  [string]$Mode,

  [Parameter(Position = 1)]
  [double]$Seconds = 30,

  [Parameter(Position = 2)]
  [string]$OutBase = 'capture',

  [string]$Text = "`r`n",
  [double]$WaitAfter = 3,
  [byte]$IdleRaw = 1,        # TX raw level at rest (D0). 1 = high (default, safe)
  [byte]$RxIdleRaw = 255,    # legacy alias: RX raw level for logic 1. 255 = auto; 1 = normal; 0 = inverted
  [double]$K = 0,            # samples/bit; 0 = auto-calibrate
  [int]$Pol = -1,            # -1 = auto (1 = inverted, 0 = normal)
  [uint32]$SampleBaud = 800000,  # bit-bang sampling rate; 800000 is the tested default (some rates give non-uniform sampling)
  [string]$SessionLog = '',
  [string]$ComSerial = '',   # optional: FT232 serial number (empty = device 0)
  [string]$PokeText = 'x'    # poke mode: character(s) sent each second (printable = echoed by RedBoot)
)

$ErrorActionPreference = 'Stop'

# legacy alias: -RxIdleRaw 1 (normal) => -Pol 0 ; -RxIdleRaw 0 (inverted) => -Pol 1
if ($RxIdleRaw -ne 255 -and $Pol -lt 0) { $Pol = if ($RxIdleRaw -eq 1) { 0 } else { 1 } }

if (-not ('AsInUart.InUart' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Threading;
using System.Diagnostics;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace AsInUart {
public static class InUart {
  [DllImport("ftd2xx.dll")] public static extern int FT_Open(int deviceNumber, out IntPtr handle);
  [DllImport("ftd2xx.dll")] public static extern int FT_OpenEx([MarshalAs(UnmanagedType.LPStr)] string pArg, uint flags, out IntPtr handle);
  [DllImport("ftd2xx.dll")] public static extern int FT_Close(IntPtr handle);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetBaudRate(IntPtr handle, uint baud);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetBitMode(IntPtr handle, byte mask, byte mode);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetUSBParameters(IntPtr handle, uint inSize, uint outSize);
  [DllImport("ftd2xx.dll")] public static extern int FT_Write(IntPtr handle, byte[] buf, uint count, out uint written);
  [DllImport("ftd2xx.dll")] public static extern int FT_Read(IntPtr handle, byte[] buf, uint count, out uint read);
  [DllImport("ftd2xx.dll")] public static extern int FT_Purge(IntPtr handle, uint mask);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetTimeouts(IntPtr handle, uint readTimeout, uint writeTimeout);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetLatencyTimer(IntPtr handle, byte timer);

  public static IntPtr Open(string serial) {
    IntPtr h;
    int r = (serial != null && serial.Length > 0)
      ? FT_OpenEx(serial, 1, out h)          // 1 = FT_OPEN_BY_SERIAL_NUMBER
      : FT_Open(0, out h);
    if (r != 0) return IntPtr.Zero;
    FT_SetTimeouts(h, 20, 20);
    FT_SetLatencyTimer(h, 1);
    FT_SetUSBParameters(h, 65536, 65536);    // big USB buffers -> ~0.5% sample loss
    return h;
  }

  public static void Close(IntPtr h) { FT_SetBitMode(h, 0x00, 0x00); FT_Close(h); }

  public static int Config(IntPtr h, uint baud, byte idleRaw) {
    FT_SetBitMode(h, 0x00, 0x00);              // reset -> UART
    int r = FT_SetBitMode(h, 0x01, 0x01);      // async bit-bang; D0 (TXD) output
    r = FT_SetBaudRate(h, baud);
    uint w; byte[] b = { idleRaw };
    FT_Write(h, b, 1, out w);                  // TXD at rest
    FT_Purge(h, 3);
    return r;
  }

  public static void Sample(IntPtr h, int ms, List<int> idx, List<byte> lvl, ref long total, ref int prev) {
    Stopwatch sw = Stopwatch.StartNew();
    byte[] buf = new byte[16384];
    while (sw.ElapsedMilliseconds < ms) {
      uint rd; int rr = FT_Read(h, buf, 4096, out rd);
      if (rd > 0) {
        for (uint i = 0; i < rd; i++) {
          byte v = (byte)((buf[i] & 0x02) != 0 ? 1 : 0);   // D1 = RXD
          if (prev < 0) { prev = v; }
          else if (v != prev) { idx.Add((int)(total + i)); lvl.Add(v); prev = v; }
        }
        total += rd;
      } else if (rr != 0) break;
    }
  }

  // logic 1 (idle/stop) => IdleRaw; logic 0 (start/data 0) => 1 - IdleRaw
  public static byte[] TxFrame(char c, int spb, byte idleRaw) {
    List<int> bits = new List<int>();
    bits.Add(0);                                 // start
    int ch = (int)c;
    for (int j = 0; j < 8; j++) bits.Add((ch >> j) & 1);
    bits.Add(1); bits.Add(1);                    // stop + idle
    byte one = idleRaw;
    byte zero = (byte)(1 - idleRaw);
    List<byte> buf = new List<byte>(bits.Count * spb);
    foreach (int b in bits) { byte v = b == 1 ? one : zero; for (int i = 0; i < spb; i++) buf.Add(v); }
    return buf.ToArray();
  }

  public static void Tx(IntPtr h, byte[] buf) { uint w; FT_Write(h, buf, (uint)buf.Length, out w); }

  static bool Good(byte b) {
    return (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 32 || b == 10 || b == 13 || b == 9 ||
           b == 46 || b == 44 || b == 59 || b == 58 || b == 45 || b == 95 || b == 47 || b == 40 || b == 41 || b == 91 || b == 93 ||
           b == 60 || b == 62 || b == 61 || b == 43 || b == 42 || b == 35 || b == 39 || b == 34 || b == 33 || b == 63 || b == 36 ||
           b == 37 || b == 38 || b == 124 || b == 64 || b == 94 || b == 126 || b == 96;
  }

  // inv=1: inverted logic (start = edge to raw 1); inv=0: normal UART (start = edge to raw 0)
  static void Scan(int[] idx, byte[] lvl, double k, int inv, out int nv, out int good, out int ferr, out List<int> starts, out List<byte> bytes) {
    nv = 0; good = 0; ferr = 0; starts = new List<int>(); bytes = new List<byte>();
    int n = idx.Length; int p = 0;
    byte startLvl = inv == 1 ? (byte)1 : (byte)0;
    while (p < n) {
      if (lvl[p] != startLvl) { p++; continue; }
      int t0 = idx[p]; int q = p; int acc = 0;
      for (int j = 0; j < 8; j++) {
        int s = (int)Math.Round(t0 + (1.5 + j) * k);
        while (q < n - 1 && idx[q + 1] <= s) q++;
        bool bitOne = inv == 1 ? lvl[q] == 0 : lvl[q] == 1;
        if (bitOne) acc |= (1 << j);
      }
      int sStop = (int)Math.Round(t0 + 9.5 * k);
      while (q < n - 1 && idx[q + 1] <= sStop) q++;
      bool stopOk = inv == 1 ? lvl[q] == 0 : lvl[q] == 1;
      if (stopOk) {
        nv++; byte b = (byte)acc; if (Good(b)) good++;
        starts.Add(t0); bytes.Add(b);
      } else ferr++;
      p = q + 1;
    }
  }

  static string BuildText(List<int> starts, List<byte> bytes, double rate, out int nv, out int good) {
    nv = starts.Count; good = 0;
    StringBuilder txt = new StringBuilder();
    long gap = (long)(1.5 * rate);
    for (int i = 0; i < bytes.Count; i++) {
      if (Good(bytes[i])) good++;
      if (i > 0 && starts[i] - starts[i - 1] > gap) {
        txt.AppendLine();
        txt.AppendLine("===== [gap " + ((starts[i] - starts[i - 1]) / rate).ToString("F1") + " s @ " + (starts[i] / rate).ToString("F1") + " s] =====");
      }
      byte b = bytes[i];
      if (b == 10) txt.Append('\n');
      else if (b == 13) { }
      else if (b >= 32 && b < 127) txt.Append((char)b);
      else txt.Append('.');
    }
    return txt.ToString();
  }

  static void Best(int[] idx, byte[] lvl, double rate, bool sweep, double fixedK, int fixedPol, out string stats, out double outK, out int outPol) {
    double bestScore = -1; double bestK = 0; int bestPol = 0; int bestNv = 0, bestGood = 0, bestFerr = 0;
    int[] pols = fixedPol >= 0 ? new int[] { fixedPol } : new int[] { 1, 0 };
    foreach (int inv in pols) {
      if (sweep) {
        int nv, good, ferr; List<int> st; List<byte> by;
        // center the sweep on the k expected for a 115200 baud stream at this
        // sampling rate (bit time = 8.68 us) so any uniform rate works
        double expectedK = rate * 8.68e-6;
        double kLo = Math.Max(1.5, expectedK * 0.93);
        double kHi = expectedK * 1.07;
        for (double k = kLo; k <= kHi; k += 0.01) {
          Scan(idx, lvl, k, inv, out nv, out good, out ferr, out st, out by);
          if (nv < 20) continue;
          double score = 100.0 * good / nv;
          if (score > bestScore || (score == bestScore && nv > bestNv)) {
            bestScore = score; bestK = k; bestPol = inv; bestNv = nv; bestGood = good; bestFerr = ferr;
          }
        }
      } else {
        int nv, good, ferr; List<int> st; List<byte> by;
        Scan(idx, lvl, fixedK, inv, out nv, out good, out ferr, out st, out by);
        if (nv < 20) continue;
        double score = 100.0 * good / nv;
        if (score > bestScore) { bestScore = score; bestK = fixedK; bestPol = inv; bestNv = nv; bestGood = good; bestFerr = ferr; }
      }
    }
    outK = bestK; outPol = bestPol;
    stats = "pol=" + (bestPol == 1 ? "inverted" : "normal") + " k=" + bestK.ToString("F2") + " (~" + (rate / Math.Max(0.01, bestK)).ToString("F0") + " baud) | frames=" + bestNv +
            " readable=" + bestGood + " (" + (100.0 * bestGood / Math.Max(1, bestNv)).ToString("F1") + "%) errors=" + bestFerr;
  }

  public static string DecodeAuto(int[] idx, byte[] lvl, double rate, out string stats) {
    double k; int pol; stats = "";
    Best(idx, lvl, rate, true, 0, -1, out stats, out k, out pol);
    if (k <= 0) { stats = "no valid frames"; return ""; }
    int nv, good, ferr; List<int> starts; List<byte> bytes;
    Scan(idx, lvl, k, pol, out nv, out good, out ferr, out starts, out bytes);
    stats = "pol=" + (pol == 1 ? "inverted" : "normal") + " k=" + k.ToString("F2") + " (~" + (rate / k).ToString("F0") + " baud) | frames=" + nv +
            " readable=" + good + " (" + (100.0 * good / Math.Max(1, nv)).ToString("F1") + "%) errors=" + ferr;
    return BuildText(starts, bytes, rate, out nv, out good);
  }

  public static string DecodeFixed(int[] idx, byte[] lvl, double rate, double k, int pol, out string stats) {
    int nv, good, ferr; List<int> starts; List<byte> bytes;
    Scan(idx, lvl, k, pol, out nv, out good, out ferr, out starts, out bytes);
    stats = "pol=" + (pol == 1 ? "inverted" : "normal") + " k=" + k.ToString("F2") + " (~" + (rate / Math.Max(0.01, k)).ToString("F0") + " baud) | frames=" + nv +
            " readable=" + good + " (" + (100.0 * good / Math.Max(1, nv)).ToString("F1") + "%) errors=" + ferr;
    return BuildText(starts, bytes, rate, out nv, out good);
  }

  // Incremental decode: scans only from fromPos (index into the transitions array),
  // so the terminal loop never reprocesses the whole history. If the last frame is
  // incomplete (stop bit beyond the end of data), it is left pending (nextPos = its
  // start edge) and retried when more samples arrive.
  public static string DecodeFrom(int[] idx, byte[] lvl, double rate, double k, int pol, int fromPos, long total, double lastStart, out int nextPos, out double newLastStart, out string stats) {
    int nv = 0, good = 0, ferr = 0;
    var starts = new List<int>(); var bytes = new List<byte>();
    int n = idx.Length; int p = Math.Max(0, fromPos);
    byte startLvl = pol == 1 ? (byte)1 : (byte)0;
    while (p < n) {
      if (lvl[p] != startLvl) { p++; continue; }
      int t0 = idx[p]; int q = p; int acc = 0;
      for (int j = 0; j < 8; j++) {
        int s = (int)Math.Round(t0 + (1.5 + j) * k);
        while (q < n - 1 && idx[q + 1] <= s) q++;
        bool bitOne = pol == 1 ? lvl[q] == 0 : lvl[q] == 1;
        if (bitOne) acc |= (1 << j);
      }
      int sStop = (int)Math.Round(t0 + 9.5 * k);
      // a frame is complete once its stop-bit sampling point lies within the
      // RECEIVED samples (total) -- a clean frame ends without any further
      // transition (stop -> idle is the same level), so idx[n-1] is NOT a
      // valid boundary; using it held every keystroke pending until the next
      if (sStop >= total) { nextPos = p; break; }
      while (q < n - 1 && idx[q + 1] <= sStop) q++;
      bool stopOk = pol == 1 ? lvl[q] == 0 : lvl[q] == 1;
      if (stopOk) { nv++; byte b = (byte)acc; if (Good(b)) good++; starts.Add(t0); bytes.Add(b); }
      p = q + 1;
    }
    nextPos = p;
    newLastStart = lastStart;
    var sb = new StringBuilder();
    long gap = (long)(1.5 * rate);
    for (int i = 0; i < bytes.Count; i++) {
      double prevStart = i == 0 ? lastStart : starts[i - 1];
      if (prevStart >= 0 && starts[i] - prevStart > gap) {
        sb.AppendLine();
        sb.AppendLine("===== [gap " + ((starts[i] - prevStart) / rate).ToString("F1") + " s @ " + (starts[i] / rate).ToString("F1") + " s] =====");
      }
      byte b = bytes[i];
      if (b == 10) sb.Append('\n');
      else if (b == 13) { }
      else if (b >= 32 && b < 127) sb.Append((char)b);
      else sb.Append('.');
      newLastStart = starts[i];
    }
    stats = "pol=" + (pol == 1 ? "inverted" : "normal") + " k=" + k.ToString("F2") + " (~" + (rate / Math.Max(0.01, k)).ToString("F0") + " baud) | frames=" + nv +
            " readable=" + good + " (" + (100.0 * good / Math.Max(1, nv)).ToString("F1") + "%) errors=" + ferr;
    return sb.ToString();
  }

  public static void Calibrate(int[] idx, byte[] lvl, double rate, out double k, out int pol, out string stats) {
    stats = "";
    Best(idx, lvl, rate, true, 0, -1, out stats, out k, out pol);
  }
}
}
'@ | Out-Null
}

function Get-Capture {
  param($Seconds, $IdleRaw)
  $h = [AsInUart.InUart]::Open($ComSerial)
  if ($h -eq [IntPtr]::Zero) { throw "FT_Open failed (COM busy? ftd2xx.dll missing? wrong -ComSerial?)" }
  $r = [AsInUart.InUart]::Config($h, $SampleBaud, $IdleRaw)
  $idx = New-Object 'System.Collections.Generic.List[int]' 4000000
  $lvl = New-Object 'System.Collections.Generic.List[byte]' 4000000
  $total = [long]0; $prev = -1
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  [AsInUart.InUart]::Sample($h, [int]($Seconds * 1000), $idx, $lvl, [ref]$total, [ref]$prev)
  $sw.Stop()
  [AsInUart.InUart]::Close($h)
  [pscustomobject]@{
    Idx = $idx; Lvl = $lvl; Total = $total
    Rate = ($total * 1000.0 / [Math]::Max(1, $sw.ElapsedMilliseconds))
    Elapsed = $sw.ElapsedMilliseconds
    ConfigResult = $r
  }
}

switch ($Mode) {

  'capture' {
    $cap = Get-Capture -Seconds $Seconds -IdleRaw $IdleRaw
    "CAPTURE: $($cap.Total) samples in $($cap.Elapsed) ms (rate $([math]::Round($cap.Rate)) Sa/s) | transitions=$($cap.Idx.Count) | bitmode r=$($cap.ConfigResult)"

    if ($OutBase -ne 'none') {
      $rawPath = "$OutBase.raw.csv"
      $sb = New-Object System.Text.StringBuilder
      [void]$sb.AppendLine('index,level')
      for ($i = 0; $i -lt $cap.Idx.Count; $i++) { [void]$sb.AppendLine("$($cap.Idx[$i]),$($cap.Lvl[$i])") }
      Set-Content -Path $rawPath -Value $sb.ToString() -Encoding ASCII
      "raw: $rawPath ($($cap.Idx.Count) transitions)"
    }

    $ia = $cap.Idx.ToArray(); $la = $cap.Lvl.ToArray()
    $stats = ''
    if ($K -gt 0 -and $Pol -ge 0) {
      $text = [AsInUart.InUart]::DecodeFixed($ia, $la, $cap.Rate, $K, $Pol, [ref]$stats)
    } else {
      $text = [AsInUart.InUart]::DecodeAuto($ia, $la, $cap.Rate, [ref]$stats)
    }
    "DECODED: $stats"
    if ($OutBase -ne 'none' -and $text.Length -gt 0) {
      $txtPath = "$OutBase.decoded.txt"
      Set-Content -Path $txtPath -Value $text -Encoding UTF8
      "text: $txtPath ($($text.Length) chars)"
    }
    if ($text.Length -gt 0) { $text }
  }

  'send' {
    $h = [AsInUart.InUart]::Open($ComSerial)
    if ($h -eq [IntPtr]::Zero) { throw "FT_Open failed" }
    [AsInUart.InUart]::Config($h, $SampleBaud, $IdleRaw) | Out-Null
    $idx = New-Object 'System.Collections.Generic.List[int]' 4000000
    $lvl = New-Object 'System.Collections.Generic.List[byte]' 4000000
    $total = [long]0; $prev = -1
    [AsInUart.InUart]::Sample($h, 400, $idx, $lvl, [ref]$total, [ref]$prev)
    foreach ($ch in $Text.ToCharArray()) {
      $frame = [AsInUart.InUart]::TxFrame($ch, 7, $IdleRaw)
      [AsInUart.InUart]::Tx($h, $frame)
      Start-Sleep -Milliseconds 2
    }
    "sent: '$($Text -replace "`r", '\r' -replace "`n", '\n')' ($($Text.Length) chars) - waiting $WaitAfter s..."
    [AsInUart.InUart]::Sample($h, [int]($WaitAfter * 1000), $idx, $lvl, [ref]$total, [ref]$prev)
    [AsInUart.InUart]::Close($h)
    $ia = $idx.ToArray(); $la = $lvl.ToArray()
    $rate = $total * 1000.0 / [Math]::Max(1, [double]$WaitAfter * 1000 + 400)
    $stats = ''
    if ($K -gt 0 -and $Pol -ge 0) {
      $text = [AsInUart.InUart]::DecodeFixed($ia, $la, $rate, $K, $Pol, [ref]$stats)
    } else {
      $text = [AsInUart.InUart]::DecodeAuto($ia, $la, $rate, [ref]$stats)
    }
    "REPLY ($stats):"
    if ($text.Length -gt 0) { $text } else { '(no data received)' }
  }

  'poke' {
    # poke the console during boot: send CR every ~1 s while sampling the board
    # TX line. Uses a single TX polarity ($IdleRaw). WARNING: do NOT poke with a
    # polarity that holds the line LOW on a normal-polarity board RX -- that is a
    # UART BREAK, which the Linux kernel treats as Magic SysRq (some SysRq
    # commands are destructive: b/o/e/i/u).
    $h = [AsInUart.InUart]::Open($ComSerial)
    if ($h -eq [IntPtr]::Zero) { throw "FT_Open failed (COM busy?)" }
    [AsInUart.InUart]::Config($h, $SampleBaud, $IdleRaw) | Out-Null
    $idx = New-Object 'System.Collections.Generic.List[int]' 4000000
    $lvl = New-Object 'System.Collections.Generic.List[byte]' 4000000
    $total = [long]0; $prev = -1
    [AsInUart.InUart]::Sample($h, 400, $idx, $lvl, [ref]$total, [ref]$prev)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $deadline = $Seconds
    $sent = 0
    while ($sw.Elapsed.TotalSeconds -lt $deadline) {
      foreach ($pch in $PokeText.ToCharArray()) {
        $frame = [AsInUart.InUart]::TxFrame($pch, 7, $IdleRaw)
        [AsInUart.InUart]::Tx($h, $frame)
        $sent++
        Start-Sleep -Milliseconds 5
      }
      [AsInUart.InUart]::Sample($h, 1000, $idx, $lvl, [ref]$total, [ref]$prev)
    }
    [AsInUart.InUart]::Close($h)
    if ($OutBase -ne 'none') {
      $sb = New-Object System.Text.StringBuilder
      [void]$sb.AppendLine('index,level')
      for ($i = 0; $i -lt $idx.Count; $i++) { [void]$sb.AppendLine("$($idx[$i]),$($lvl[$i])") }
      Set-Content -Path "$OutBase.raw.csv" -Value $sb.ToString() -Encoding ASCII
      "raw: $OutBase.raw.csv ($($idx.Count) transitions)"
    }
    $rate = $total * 1000.0 / [Math]::Max(1, $sw.ElapsedMilliseconds)
    "POKE: $sent CRs enviados (IdleRaw=$IdleRaw) | transicoes=$($idx.Count) | taxa $([math]::Round($rate)) Sa/s"
    $ia = $idx.ToArray(); $la = $lvl.ToArray()
    $stats = ''
    if ($K -gt 0 -and $Pol -ge 0) {
      $text = [AsInUart.InUart]::DecodeFixed($ia, $la, $rate, $K, $Pol, [ref]$stats)
    } else {
      $text = [AsInUart.InUart]::DecodeAuto($ia, $la, $rate, [ref]$stats)
    }
    "DECODED ($stats):"
    if ($text.Length -gt 0) { $text } else { '(no data received)' }
  }

  'terminal' {
    $h = [AsInUart.InUart]::Open($ComSerial)
    if ($h -eq [IntPtr]::Zero) { throw "FT_Open failed (COM busy?)" }
    [AsInUart.InUart]::Config($h, $SampleBaud, $IdleRaw) | Out-Null
    $idx = New-Object 'System.Collections.Generic.List[int]' 4000000
    $lvl = New-Object 'System.Collections.Generic.List[byte]' 4000000
    $total = [long]0; $prev = -1
    [Console]::TreatControlCAsInput = $true
    $lastLen = 0
    $lastCount = 0
    $scanPos = 0
    $lastStart = -1.0
    $swAll = [System.Diagnostics.Stopwatch]::StartNew()
    $logSb = New-Object System.Text.StringBuilder
    $rate = 807516.0
    $kk = if ($K -gt 0) { $K } else { 0.0 }
    $pp = if ($Pol -ge 0) { $Pol } else { -1 }
    "terminal open (FT232 bit-bang $SampleBaud baud sampling, polarity/k auto). Ctrl+C to exit."
    "hints: Enter sends CR | printable keys are sent as typing | nothing is written to flash by this script."
    try {
      while ($true) {
        [AsInUart.InUart]::Sample($h, 20, $idx, $lvl, [ref]$total, [ref]$prev)
        if ($idx.Count -gt $lastCount) {
          $rate = $total * 1000.0 / $swAll.ElapsedMilliseconds
          $ia = $idx.ToArray(); $la = $lvl.ToArray()
          if ($kk -le 0 -or $pp -lt 0) {
            $stats = ''
            $text = [AsInUart.InUart]::DecodeAuto($ia, $la, $rate, [ref]$stats)
            if ($text.Length -gt $lastLen) {
              $new = $text.Substring($lastLen)
              [Console]::Write($new)
              [void]$logSb.Append($new)
              $lastLen = $text.Length
            }
            if ($text.Length -gt 40) {
              $k2 = 0.0; $p2 = 0
              [AsInUart.InUart]::Calibrate($ia, $la, $rate, [ref]$k2, [ref]$p2, [ref]$stats)
              if ($k2 -gt 0) { $kk = $k2; $pp = $p2; "calibrated: $stats"; $scanPos = $ia.Length; $lastStart = -1.0 }
            }
            $lastCount = $idx.Count
          } else {
            $stats = ''
            $nextPos = 0; $newLast = 0.0
            $text = [AsInUart.InUart]::DecodeFrom($ia, $la, $rate, $kk, $pp, $scanPos, $total, $lastStart, [ref]$nextPos, [ref]$newLast, [ref]$stats)
            $scanPos = $nextPos; $lastStart = $newLast
            if ($text.Length -gt 0) {
              [Console]::Write($text)
              [void]$logSb.Append($text)
            }
            $lastCount = $idx.Count
          }
        }
        if ([Console]::KeyAvailable) {
          $key = [Console]::ReadKey($true)
          if (($key.Modifiers -band [System.ConsoleModifiers]::Control) -and $key.Key -eq [System.ConsoleKey]::C) { break }
          $ch = [char]0
          if ($key.Key -eq [System.ConsoleKey]::Enter) { $ch = [char]13 }
          elseif ($key.Key -eq [System.ConsoleKey]::Backspace) { $ch = [char]8 }
          elseif ($key.KeyChar -ne [char]0) { $ch = $key.KeyChar }
          if ($ch -ne [char]0) {
            $frame = [AsInUart.InUart]::TxFrame($ch, 7, $IdleRaw)
            [AsInUart.InUart]::Tx($h, $frame)
            [void]$logSb.Append("<TX:$([int]$ch)>")
            Start-Sleep -Milliseconds 2
          }
        }
      }
    } finally {
      [AsInUart.InUart]::Close($h)
      [Console]::TreatControlCAsInput = $false
      ""
      "session ended. $($logSb.Length) chars in log."
      if ($SessionLog -ne '') { Set-Content -Path $SessionLog -Value $logSb.ToString() -Encoding UTF8; "log: $SessionLog" }
    }
  }
}
