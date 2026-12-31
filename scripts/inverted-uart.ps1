# SPDX-License-Identifier: GPL-2.0-or-later
#requires -Version 5.1
<#
.SYNOPSIS
  Inverted serial console for Asustor AS-202TE via FT232R (COM) in bit-bang mode.

.DESCRIPTION
  The NAS ttyS0 console is UART 115200 8N1 with INVERTED polarity
  (idle = LOW, start bit = HIGH). The FT232 normal UART mode cannot decode
  it, so this script:
    - RX: samples the RXD pin in bit-bang mode at 800 kbaud (~807.5 kSa/s
          uniformly) and decodes in software (k ~6.90 samples/bit, 8N1,
          INVERTED by default; use -RxIdleRaw 1 for normal-polarity RX).
    - TX: writes a precomputed buffer to TXD (D0); in async bit-bang each
          written byte leaves as 1 sample at the sampling clock, so
          1 character = 10 bits x 7 samples = 70 bytes.

  Modes:
    capture <seconds> <OutBase> [-K 0]       capture and decode (K=0 => auto)
    send    [-Text "cmd"] [-WaitAfter 3]     send text and decode the reply
    terminal                                 interactive (Ctrl+C to exit)

.EXAMPLE
  .\inverted-uart.ps1 capture 300 boot1
  .\inverted-uart.ps1 send -Text "`r" -WaitAfter 3
  .\inverted-uart.ps1 terminal
  .\inverted-uart.ps1 capture 30 rxtest -RxIdleRaw 1   # normal-polarity RX probe
  .\inverted-uart.ps1 terminal -IdleRaw 1              # normal-polarity TX
#>
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [ValidateSet('capture', 'send', 'terminal')]
  [string]$Mode,

  [Parameter(Position = 1)]
  [double]$Seconds = 30,

  [Parameter(Position = 2)]
  [string]$OutBase = 'capture',

  [string]$Text = "`r`n",
  [double]$WaitAfter = 3,
  [byte]$IdleRaw = 0,        # TX raw level for logic 1 (idle/stop). 0 = inverted (default), 1 = normal
  [byte]$RxIdleRaw = 0,      # RX raw level for logic 1 (idle/stop). 0 = inverted (default), 1 = normal
  [double]$K = 0,            # samples/bit; 0 = auto-calibrate (capture) / 6.90 (others)
  [string]$SessionLog = '',
  [string]$ComSerial = ''    # optional: FT232 serial (empty = device 0)
)

$ErrorActionPreference = 'Stop'

if (-not ('AsInUart4.InUart' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Threading;
using System.Diagnostics;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace AsInUart4 {
public static class InUart {
  [DllImport("ftd2xx.dll")] public static extern int FT_Open(int deviceNumber, out IntPtr handle);
  [DllImport("ftd2xx.dll", CharSet = CharSet.Ansi)] public static extern int FT_OpenEx([MarshalAs(UnmanagedType.LPStr)] string pArg1, uint flags, out IntPtr handle);
  [DllImport("ftd2xx.dll")] public static extern uint FT_CreateDeviceInfoList(out uint lpdwNumDevs);
  [DllImport("ftd2xx.dll", CharSet = CharSet.Ansi)] public static extern uint FT_GetDeviceInfoDetail(uint dwIndex, out uint lpdwFlags, out uint lpdwType, out uint lpdwID, out uint lpdwLocId, byte[] lpccSerialNumber, byte[] lpccDescription, out IntPtr lpftHandle);
  [DllImport("ftd2xx.dll")] public static extern int FT_Close(IntPtr handle);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetBaudRate(IntPtr handle, uint baud);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetBitMode(IntPtr handle, byte mask, byte mode);
  [DllImport("ftd2xx.dll")] public static extern int FT_Write(IntPtr handle, byte[] buf, uint count, out uint written);
  [DllImport("ftd2xx.dll")] public static extern int FT_Read(IntPtr handle, byte[] buf, uint count, out uint read);
  [DllImport("ftd2xx.dll")] public static extern int FT_Purge(IntPtr handle, uint mask);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetTimeouts(IntPtr handle, uint readTimeout, uint writeTimeout);
  [DllImport("ftd2xx.dll")] public static extern int FT_SetLatencyTimer(IntPtr handle, byte timer);

  public static int LastError = 0;

  public static string DescribeError(int code) {
    switch (code) {
      case 0: return "0 (FT_OK)";
      case 1: return "1 (FT_INVALID_HANDLE)";
      case 2: return "2 (FT_DEVICE_NOT_FOUND) - no FTDI device / driver not bound";
      case 3: return "3 (FT_DEVICE_NOT_OPENED) - device busy (COM4 held by PuTTY/other app?) or driver conflict";
      case 4: return "4 (FT_IO_ERROR)";
      case 5: return "5 (FT_INSUFFICIENT_RESOURCES)";
      case 6: return "6 (FT_INVALID_PARAMETER)";
      case 7: return "7 (FT_INVALID_BAUD_RATE)";
      case 10: return "10 (FT_FAILED_TO_WRITE_DEVICE)";
      case 16: return "16 (FT_INVALID_ARGS)";
      case 17: return "17 (FT_NOT_SUPPORTED) - wrong driver (VCP-only?) or device not FT232R";
      default: return code.ToString() + " (FT_STATUS)";
    }
  }

  public static string DeviceList() {
    uint n = 0;
    uint st = FT_CreateDeviceInfoList(out n);
    if (st != 0) return "FTDI device list failed: " + st;
    StringBuilder sb = new StringBuilder();
    sb.Append("FTDI devices visible to D2XX: " + n);
    for (uint i = 0; i < n; i++) {
      uint flags, type, id, loc;
      IntPtr hnd;
      byte[] ser = new byte[64];
      byte[] desc = new byte[64];
      st = FT_GetDeviceInfoDetail(i, out flags, out type, out id, out loc, ser, desc, out hnd);
      if (st != 0) { sb.Append("\n  [" + i + "] info failed (" + st + ")"); continue; }
      string s = Encoding.ASCII.GetString(ser);
      string d = Encoding.ASCII.GetString(desc);
      int zs = s.IndexOf('\0'); if (zs >= 0) s = s.Substring(0, zs);
      int zd = d.IndexOf('\0'); if (zd >= 0) d = d.Substring(0, zd);
      sb.Append("\n  [" + i + "] serial='" + s + "' desc='" + d + "' type=" + type + " locId=0x" + loc.ToString("X8"));
    }
    return sb.ToString();
  }

  public static IntPtr Open(string serial) {
    IntPtr h;
    int rc;
    if (!string.IsNullOrEmpty(serial)) rc = FT_OpenEx(serial, 1, out h); // FT_OPEN_BY_SERIAL_NUMBER
    else rc = FT_Open(0, out h);
    LastError = rc;
    if (rc != 0) return IntPtr.Zero;
    FT_SetTimeouts(h, 20, 20);
    FT_SetLatencyTimer(h, 1);
    return h;
  }

  public static IntPtr Open() { return Open(""); }

  public static int Close(IntPtr h) { return FT_Close(h); }

  public static int Config(IntPtr h, uint baud, byte idleRaw) {
    FT_SetBitMode(h, 0x00, 0x00);              // reset -> UART
    int r = FT_SetBitMode(h, 0x01, 0x01);      // async bit-bang; D0 (TXD) output
    r = FT_SetBaudRate(h, baud);
    uint w; byte[] b = { idleRaw };
    FT_Write(h, b, 1, out w);                  // TXD at idle
    FT_Purge(h, 3);
    return r;
  }

  public static void Sample(IntPtr h, int ms, List<int> idx, List<byte> lvl, ref long total, ref int prev) {
    Stopwatch sw = Stopwatch.StartNew();
    byte[] buf = new byte[4096];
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

  // logic 1 (idle/stop) => idleRaw; logic 0 (start/0) => 1 - idleRaw
  public static byte[] TxFrame(char c, int spb, byte idleRaw) {
    List<int> bits = new List<int>();
    bits.Add(0);                                 // start
    int ch = (int)c;
    for (int j = 0; j < 8; j++) bits.Add((ch >> j) & 1);
    bits.Add(1); bits.Add(1);                    // stop + idle
    byte one = (byte)(idleRaw == 0 ? 0 : 1);     // raw level for logic 1
    byte zero = (byte)(idleRaw == 0 ? 1 : 0);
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

  static void Scan(int[] idx, byte[] lvl, double k, int rxIdleRaw, out int nv, out int good, out int ferr, out List<int> starts, out List<byte> bytes) {
    nv = 0; good = 0; ferr = 0; starts = new List<int>(); bytes = new List<byte>();
    int n = idx.Length; int p = 0;
    int startRaw = 1 - rxIdleRaw;
    while (p < n) {
      if (lvl[p] != startRaw) { p++; continue; }  // transition to start level
      int t0 = idx[p]; int q = p; int acc = 0;
      for (int j = 0; j < 8; j++) {
        int s = (int)Math.Round(t0 + (1.5 + j) * k);
        while (q < n - 1 && idx[q + 1] <= s) q++;
        if (lvl[q] == rxIdleRaw) acc |= (1 << j); // logic 1 = idle raw level
      }
      int sStop = (int)Math.Round(t0 + 9.5 * k);
      while (q < n - 1 && idx[q + 1] <= sStop) q++;
      if (lvl[q] == rxIdleRaw) {                  // logical stop 1 = idle raw level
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

  public static string DecodeAll(int[] idx, byte[] lvl, double rate, int rxIdleRaw, out string stats) {
    double bestK = 0, bestScore = -1; int bestNv = 0, bestGood = 0, bestFerr = 0;
    int nv, good, ferr; List<int> st; List<byte> by;
    for (double k = 6.5; k <= 7.4; k += 0.01) {
      Scan(idx, lvl, k, rxIdleRaw, out nv, out good, out ferr, out st, out by);
      if (nv < 20) continue;
      double score = 100.0 * good / nv;
      if (score > bestScore || (score == bestScore && nv > bestNv)) {
        bestScore = score; bestK = k; bestNv = nv; bestGood = good; bestFerr = ferr;
      }
    }
    if (bestK <= 0) { stats = "no valid frames"; return ""; }
    List<int> starts; List<byte> bytes;
    Scan(idx, lvl, bestK, rxIdleRaw, out nv, out good, out ferr, out starts, out bytes);
    string text = BuildText(starts, bytes, rate, out nv, out good);
    stats = "k=" + bestK.ToString("F2") + " (~" + (rate / bestK).ToString("F0") + " baud) | frames=" + nv +
            " readable=" + good + " (" + (100.0 * good / Math.Max(1, nv)).ToString("F1") + "%) errors=" + ferr;
    return text;
  }

  public static string DecodeFixed(int[] idx, byte[] lvl, double k, double rate, int rxIdleRaw, out string stats) {
    int nv, good, ferr; List<int> starts; List<byte> bytes;
    Scan(idx, lvl, k, rxIdleRaw, out nv, out good, out ferr, out starts, out bytes);
    string text = BuildText(starts, bytes, rate, out nv, out good);
    stats = "k=" + k.ToString("F2") + " (~" + (rate / k).ToString("F0") + " baud) | frames=" + nv +
            " readable=" + good + " (" + (100.0 * good / Math.Max(1, nv)).ToString("F1") + "%) errors=" + ferr;
    return text;
  }
}
}
'@ | Out-Null
}

function OpenUart {
  try {
    $h = [AsInUart4.InUart]::Open($ComSerial)
  } catch [System.DllNotFoundException] {
    throw "ftd2xx.dll not found (install FTDI D2XX driver or copy ftd2xx.dll to System32/SysWOW64 matching PowerShell bitness: $([Environment]::Is64BitProcess))"
  } catch [System.BadImageFormatException] {
    throw "ftd2xx.dll bitness mismatch (PowerShell Is64BitProcess=$([Environment]::Is64BitProcess)); use the matching ftd2xx.dll"
  }
  if ($h -eq [IntPtr]::Zero) {
    $code = [AsInUart4.InUart]::LastError
    $msg = "FT_Open failed: " + [AsInUart4.InUart]::DescribeError($code)
    $msg += "`n" + [AsInUart4.InUart]::DeviceList()
    $msg += "`nhints: close PuTTY/any app using COM4; unplug/replug the FT232; try -ComSerial <serial>; check Device Manager port; do not run under a different bitness than the D2XX DLL"
    throw $msg
  }
  return $h
}

function Get-Capture {
  param($Seconds, $IdleRaw)
  $h = OpenUart
  $r = [AsInUart4.InUart]::Config($h, 800000, $IdleRaw)
  $idx = New-Object 'System.Collections.Generic.List[int]'
  $lvl = New-Object 'System.Collections.Generic.List[byte]'
  $total = [long]0; $prev = -1
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  [AsInUart4.InUart]::Sample($h, [int]($Seconds * 1000), $idx, $lvl, [ref]$total, [ref]$prev)
  $sw.Stop()
  [AsInUart4.InUart]::FT_SetBitMode($h, 0, 0) | Out-Null
  [AsInUart4.InUart]::Close($h) | Out-Null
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
    if ($K -gt 0) {
      $stats = ''
      $text = [AsInUart4.InUart]::DecodeFixed($ia, $la, $K, $cap.Rate, $RxIdleRaw, [ref]$stats)
    } else {
      $stats = ''
      $text = [AsInUart4.InUart]::DecodeAll($ia, $la, $cap.Rate, $RxIdleRaw, [ref]$stats)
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
    $h = OpenUart
    [AsInUart4.InUart]::Config($h, 800000, $IdleRaw) | Out-Null
    $idx = New-Object 'System.Collections.Generic.List[int]'
    $lvl = New-Object 'System.Collections.Generic.List[byte]'
    $total = [long]0; $prev = -1
    [AsInUart4.InUart]::Sample($h, 400, $idx, $lvl, [ref]$total, [ref]$prev)   # baseline / drain FIFO
    foreach ($ch in $Text.ToCharArray()) {
      $frame = [AsInUart4.InUart]::TxFrame($ch, 7, $IdleRaw)
      [AsInUart4.InUart]::Tx($h, $frame)
      Start-Sleep -Milliseconds 2
    }
    "sent: '$($Text -replace "`r", '\r' -replace "`n", '\n')' ($($Text.Length) chars) - waiting $WaitAfter s..."
    [AsInUart4.InUart]::Sample($h, [int]($WaitAfter * 1000), $idx, $lvl, [ref]$total, [ref]$prev)
    [AsInUart4.InUart]::FT_SetBitMode($h, 0, 0) | Out-Null
    [AsInUart4.InUart]::Close($h) | Out-Null
    $ia = $idx.ToArray(); $la = $lvl.ToArray()
    $rate = $total * 1000.0 / [Math]::Max(1, [double]$WaitAfter * 1000 + 400)
    $kk = if ($K -gt 0) { $K } else { 6.90 }
    $stats = ''
    $text = [AsInUart4.InUart]::DecodeFixed($ia, $la, $kk, $rate, $RxIdleRaw, [ref]$stats)
    "REPLY ($stats):"
    if ($text.Length -gt 0) { $text } else { '(no data received)' }
  }

  'terminal' {
    $h = OpenUart
    [AsInUart4.InUart]::Config($h, 800000, $IdleRaw) | Out-Null
    $idx = New-Object 'System.Collections.Generic.List[int]'
    $lvl = New-Object 'System.Collections.Generic.List[byte]'
    $total = [long]0; $prev = -1
    [Console]::TreatControlCAsInput = $true
    $kk = if ($K -gt 0) { $K } else { 6.90 }
    $lastLen = 0
    $swAll = [System.Diagnostics.Stopwatch]::StartNew()
    $logSb = New-Object System.Text.StringBuilder
    $rate = 807516.0
    "inverted terminal open (COM4, bit-bang 800 kbaud, k=$kk). Ctrl+C to exit."
    "tips: Enter sends CR | common characters are sent as keystrokes | this script never writes to flash."
    try {
      while ($true) {
        [AsInUart4.InUart]::Sample($h, 20, $idx, $lvl, [ref]$total, [ref]$prev)
        if ($idx.Count -gt 0 -and $total -gt 0) {
          $rate = $total * 1000.0 / $swAll.ElapsedMilliseconds
          $ia = $idx.ToArray(); $la = $lvl.ToArray()
          $stats = ''
          $text = [AsInUart4.InUart]::DecodeFixed($ia, $la, $kk, $rate, $RxIdleRaw, [ref]$stats)
          if ($text.Length -gt $lastLen) {
            $new = $text.Substring($lastLen)
            [Console]::Write($new)
            [void]$logSb.Append($new)
            $lastLen = $text.Length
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
            $frame = [AsInUart4.InUart]::TxFrame($ch, 7, $IdleRaw)
            [AsInUart4.InUart]::Tx($h, $frame)
            [void]$logSb.Append("<TX:$([int]$ch)>")
            Start-Sleep -Milliseconds 2
          }
        }
      }
    } finally {
      [AsInUart4.InUart]::FT_SetBitMode($h, 0, 0) | Out-Null
      [AsInUart4.InUart]::Close($h) | Out-Null
      [Console]::TreatControlCAsInput = $false
      ""
      "session closed. $($logSb.Length) chars in log."
      if ($SessionLog -ne '') { Set-Content -Path $SessionLog -Value $logSb.ToString() -Encoding UTF8; "log: $SessionLog" }
    }
  }
}
