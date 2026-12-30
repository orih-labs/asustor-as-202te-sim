# SPDX-License-Identifier: GPL-2.0-or-later
param(
    [string]$Port = "COM4",
    [int]$Baud = 115200,
    [switch]$Hex,
    [switch]$Timestamp,
    [string]$LogFile = ""
)

$ErrorActionPreference = "Stop"

$sp = New-Object System.IO.Ports.SerialPort
$sp.PortName = $Port
$sp.BaudRate = $Baud
$sp.Parity = [System.IO.Ports.Parity]::None
$sp.DataBits = 8
$sp.StopBits = [System.IO.Ports.StopBits]::One
$sp.Handshake = [System.IO.Ports.Handshake]::None
$sp.DtrEnable = $false
$sp.RtsEnable = $false
$sp.ReadTimeout = 500
$sp.WriteTimeout = 500

$enc = [System.Text.Encoding]::GetEncoding(28591)
$writer = $null
if ($LogFile -ne "") {
    $writer = New-Object System.IO.StreamWriter($LogFile, $true, $enc)
    $writer.AutoFlush = $true
}

try {
    $sp.Open()
    Write-Host "Listening on $Port @ ${Baud} 8N1 (DTR/RTS off, no handshake). Ctrl+C to exit." -ForegroundColor Cyan

    while ($true) {
        $n = $sp.BytesToRead
        if ($n -le 0) {
            Start-Sleep -Milliseconds 20
            continue
        }
        $buf = New-Object byte[] $n
        $read = $sp.Read($buf, 0, $n)
        if ($read -le 0) { continue }

        if ($Hex) {
            $out = (($buf[0..($read - 1)] | ForEach-Object { $_.ToString("X2") }) -join " ") + "`r`n"
        } else {
            $out = $enc.GetString($buf, 0, $read)
        }
        if ($Timestamp) {
            $out = "[{0:HH:mm:ss.fff}] {1}" -f (Get-Date), $out
        }
        if ($writer) { $writer.Write($out) }
        [Console]::Out.Write($out)
        [Console]::Out.Flush()
    }
}
catch {
    Write-Host "`nError/port closed: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    if ($sp.IsOpen) { $sp.Close() }
    if ($writer) { $writer.Close() }
    Write-Host "`nStopped." -ForegroundColor Yellow
}
