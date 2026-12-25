param(
    [string]$Serial = '',
    [switch]$NoRoot
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\adb.ps1')

$adb = Get-AdbPath
if (-not $Serial) { $Serial = Get-VcamSerial -Adb $adb }

$killCmd = if ($NoRoot) {
    'pkill -x vcam_writer'
} else {
    "su -c 'pkill -x vcam_writer'"
}
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('shell', $killCmd) | ForEach-Object { Write-Host $_ }

Start-Sleep -Milliseconds 500
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @(
    'shell',
    "ps -A 2>/dev/null | grep vcam_writer || ps 2>/dev/null | grep vcam_writer || echo 'vcam_writer not running'"
) | ForEach-Object { Write-Host $_ }

Write-Host ''
Write-Host '[REQUIRED] Now stop & unload v4l2loopback and confirm the physical camera is back:'
Write-Host '  adb shell su -c "rmmod v4l2loopback"'
Write-Host '  (or disable the Magisk module and reboot)'
