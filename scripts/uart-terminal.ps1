#requires -Version 5.1
<#
.SYNOPSIS
  Plain interactive terminal for the ASUSTOR AS-202TE serial console (point B =
  NORMAL polarity) using the FT232 hardware UART via the COM4 VCP driver.

.DESCRIPTION
  At the normal-polarity connection point the console is a plain UART 115200 8N1,
  so no bit-bang trickery is needed: TX and RX both work through the standard
  COM4 serial port at 115200 8N1, no flow control. (The bit-bang tool
  inverted-uart.ps1 is only required for the INVERTED connection point.)

  Keys are sent as typed (Enter = CR, Backspace = 0x08). Ctrl+C exits.
  Everything received and sent is appended to -SessionLog when provided.

.EXAMPLE
  .\uart-terminal.ps1
  .\uart-terminal.ps1 -SessionLog sessao.txt
  .\uart-terminal.ps1 -Port COM4 -Baud 115200
#>
param(
  [string]$Port = 'COM4',
  [int]$Baud = 115200,
  [string]$SessionLog = ''
)

$ErrorActionPreference = 'Stop'

$sp = New-Object System.IO.Ports.SerialPort
$sp.PortName   = $Port
$sp.BaudRate   = $Baud
$sp.Parity     = [System.IO.Ports.Parity]::None
$sp.DataBits   = 8
$sp.StopBits   = [System.IO.Ports.StopBits]::One
$sp.Handshake  = [System.IO.Ports.Handshake]::None
$sp.DtrEnable  = $false
$sp.RtsEnable  = $false
$sp.ReadTimeout = 50
$sp.WriteTimeout = 500
$sp.Encoding   = [System.Text.Encoding]::GetEncoding(28591)  # latin1: 1 byte = 1 char
$sp.Open()

"uart terminal open ($Port @ $Baud 8N1). Ctrl+C to exit."
"hints: Enter sends CR | printable keys are sent as typing | nothing is written to flash by this script."
$log = New-Object System.Text.StringBuilder
[Console]::TreatControlCAsInput = $true
$enc = $sp.Encoding

try {
  while ($true) {
    # RX
    try {
      $chunk = $sp.ReadExisting()
      if ($chunk.Length -gt 0) {
        [Console]::Write($chunk)
        [void]$log.Append($chunk)
      }
    } catch { }
    # TX
    if ([Console]::KeyAvailable) {
      $key = [Console]::ReadKey($true)
      if (($key.Modifiers -band [System.ConsoleModifiers]::Control) -and $key.Key -eq [System.ConsoleKey]::C) { break }
      $ch = [char]0
      if ($key.Key -eq [System.ConsoleKey]::Enter) { $ch = [char]13 }
      elseif ($key.Key -eq [System.ConsoleKey]::Backspace) { $ch = [char]8 }
      elseif (($key.Modifiers -band [System.ConsoleModifiers]::Control) -and $key.Key -eq [System.ConsoleKey]::T) { $ch = [char]3 }  # Ctrl+T = send 0x03 (abort pending line, like real Ctrl+C)
      elseif ($key.KeyChar -ne [char]0) { $ch = $key.KeyChar }
      if ($ch -ne [char]0) {
        $sp.Write([string]$ch)
        [void]$log.Append("<TX:$([int]$ch)>")
      }
    }
    Start-Sleep -Milliseconds 5
  }
} finally {
  # leave the remote shell clean: abort any pending input line (e.g. PS2 "> ")
  try { $sp.Write([string][char]3); Start-Sleep -Milliseconds 150; $sp.Write([string][char]13) } catch { }
  $sp.Close()
  [Console]::TreatControlCAsInput = $false
  ""
  "session ended. $($log.Length) chars in log."
  if ($SessionLog -ne '') { Set-Content -Path $SessionLog -Value $log.ToString() -Encoding UTF8; "log: $SessionLog" }
}
