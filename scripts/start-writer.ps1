param(
    [string]$Serial = '',
    [string]$Device = '/dev/video1',
    [int]$Width = 640,
    [int]$Height = 480,
    [ValidateSet('yuyv', 'nv12')][string]$Format = 'yuyv',
    [ValidateSet('pattern', 'network')][string]$Mode = 'pattern',
    [int]$Port = 8899,
    [int]$Fps = 30,
    [switch]$NoRoot
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\adb.ps1')

$adb = Get-AdbPath
if (-not $Serial) { $Serial = Get-VcamSerial -Adb $adb }

$daemonArgs = @(
    '/data/local/tmp/vcam_writer',
    '--device', $Device,
    '--width', "$Width",
    '--height', "$Height",
    '--format', $Format
)
if ($Mode -eq 'pattern') {
    $daemonArgs += @('--input', 'pattern', '--fps', "$Fps")
} else {
    $daemonArgs += @('--input', "tcp:$Port")
}
$cmdline = $daemonArgs -join ' '
$log = '/data/local/tmp/vcam_writer.log'

# Repeated warning: shown on every start.
Write-Host ''
Write-Host '============================================================'
Write-Host ' [WARNING] Registering an external video stream as a system camera.'
Write-Host ' [WARNING] The source device MUST be yours or used with its owner''s consent.'
Write-Host ' [WARNING] Capturing another person''s camera without consent is illegal.'
Write-Host ' [REQUIRED] 1) confirm source authorization'
Write-Host '            2) be ready to stop and restore the physical camera'
Write-Host '            3) stop the writer and unload v4l2loopback when done'
Write-Host '============================================================'

$shell = if ($NoRoot) {
    "cd /data/local/tmp && nohup $cmdline > $log 2>&1 < /dev/null &"
} else {
    "su -c 'cd /data/local/tmp && nohup $cmdline > $log 2>&1 < /dev/null &'"
}
Write-Host "[*] starting: $shell"
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @('shell', $shell) | ForEach-Object { Write-Host $_ }

Start-Sleep -Milliseconds 800
Invoke-VcamAdb -Adb $adb -Serial $Serial -Arguments @(
    'shell',
    "echo --- log ---; tail -n 20 $log 2>/dev/null; echo --- proc ---; ps -A 2>/dev/null | grep vcam_writer || ps 2>/dev/null | grep vcam_writer"
) | ForEach-Object { Write-Host $_ }
