param(
    [string]$Serial = '',
    [string]$Binary = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\adb.ps1')

$adb = Get-AdbPath
if (-not $Serial) { $Serial = Get-VcamSerial -Adb $adb }

$root = Split-Path -Parent $PSScriptRoot
if (-not $Binary) { $Binary = Join-Path $root 'native\build\arm64-v8a\vcam_writer' }
if (-not (Test-Path -LiteralPath $Binary)) {
    throw "Writer binary not found: $Binary. Build it first with native\build.ps1."
}

Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('push', $Binary, '/data/local/tmp/vcam_writer') |
    ForEach-Object { Write-Host $_ }
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('shell', 'chmod 755 /data/local/tmp/vcam_writer') |
    ForEach-Object { Write-Host $_ }
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('shell', 'ls -l /data/local/tmp/vcam_writer') |
    ForEach-Object { Write-Host $_ }
