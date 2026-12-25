# Shared ADB helpers for vcam-route-a (Windows / PowerShell)
Set-StrictMode -Version Latest

function Get-AdbPath {
    if ($env:VCAM_ADB -and (Test-Path -LiteralPath $env:VCAM_ADB)) { return $env:VCAM_ADB }
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $guess = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
    if (Test-Path -LiteralPath $guess) { return $guess }
    throw 'adb.exe not found. Set $env:VCAM_ADB or add Android platform-tools to PATH.'
}

function Invoke-VcamAdb {
    # Runs adb and tolerates stderr chatter (adb prints progress/daemon messages
    # to stderr, which ErrorActionPreference=Stop would otherwise turn fatal).
    param(
        [Parameter(Mandatory = $true)][string]$Adb,
        [Parameter(Mandatory = $true)][string]$Serial,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = @(& $Adb -s $Serial @Arguments 2>&1 | ForEach-Object { "$_" })
    } finally {
        $ErrorActionPreference = $prev
    }
    return $out
}

function Get-VcamSerial {
    param([string]$Adb = (Get-AdbPath))
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = @(& $Adb devices 2>&1 | ForEach-Object { "$_" })
    } finally {
        $ErrorActionPreference = $prev
    }
    $lines = @($out | Where-Object { $_ -match '^\S+\s+(device|unauthorized|offline|authorizing)\b' })
    if ($lines.Count -eq 0) {
        throw 'No ADB device found. Connect the phone and enable USB debugging.'
    }
    $ready = @($lines | Where-Object { $_ -match '\sdevice\b' })
    if ($ready.Count -eq 0) {
        $unauth = @($lines | Where-Object { $_ -match 'unauthorized|authorizing' })
        if ($unauth.Count -gt 0) {
            throw 'Device is not authorized yet. Unlock the phone and tap "Allow USB debugging", then re-run.'
        }
        throw 'Device is not in "device" state.'
    }
    return ($ready[0] -split '\s+')[0]
}
