param([string]$Serial = '')

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\adb.ps1')

$adb = Get-AdbPath
if (-not $Serial) { $Serial = Get-VcamSerial -Adb $adb }

$root = Split-Path -Parent $PSScriptRoot
$probe = Join-Path $root 'device\probe.sh'
if (-not (Test-Path -LiteralPath $probe)) { throw "Missing probe script: $probe" }

Write-Host "[*] device: $Serial"
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('push', $probe, '/data/local/tmp/vcam_probe.sh') |
    ForEach-Object { Write-Host $_ }

$out = Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('shell', 'sh /data/local/tmp/vcam_probe.sh')

$artifacts = Join-Path $root 'artifacts'
New-Item -ItemType Directory -Force -Path $artifacts | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$file = Join-Path $artifacts "probe-$Serial-$stamp.txt"
$out | Set-Content -LiteralPath $file -Encoding UTF8
$out | ForEach-Object { Write-Host $_ }
Write-Host "`n[*] saved: $file"
