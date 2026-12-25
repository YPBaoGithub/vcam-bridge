param(
    [ValidateSet('arm64-v8a', 'armeabi-v7a', 'x86_64')]
    [string]$Abi = 'arm64-v8a',
    [string]$Ndk = '',
    [int]$Api = 30
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

# --- locate NDK ---
if (-not $Ndk) { $Ndk = $env:ANDROID_NDK_HOME }
if (-not $Ndk) { $Ndk = $env:ANDROID_NDK_ROOT }
if (-not $Ndk) {
    $sdk = if ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT }
           elseif ($env:ANDROID_HOME) { $env:ANDROID_HOME }
           else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $ndkDir = Join-Path $sdk 'ndk'
    if (Test-Path -LiteralPath $ndkDir) {
        $latest = Get-ChildItem -LiteralPath $ndkDir -Directory | Sort-Object Name -Descending | Select-Object -First 1
        if ($latest) { $Ndk = $latest.FullName }
    }
}
if (-not $Ndk -or -not (Test-Path -LiteralPath $Ndk)) {
    throw "NDK not found. Set `$env:ANDROID_NDK_HOME or pass -Ndk <path> (install via Android Studio / SDK Manager)."
}

$hostTag = 'windows-x86_64'
$bin = Join-Path $Ndk "toolchains\llvm\prebuilt\$hostTag\bin"
if (-not (Test-Path -LiteralPath $bin)) {
    throw "NDK toolchain not found at $bin"
}

$triple = switch ($Abi) {
    'arm64-v8a'   { 'aarch64-linux-android' }
    'armeabi-v7a' { 'armv7a-linux-androideabi' }
    'x86_64'      { 'x86_64-linux-android' }
}

$cc = Join-Path $bin "$triple$Api-clang.cmd"
if (-not (Test-Path -LiteralPath $cc)) { $cc = Join-Path $bin "$triple$Api-clang" }
if (-not (Test-Path -LiteralPath $cc)) { throw "clang wrapper not found: $triple$Api-clang" }

$src = Join-Path $here 'vcam_writer.c'
$outDir = Join-Path $here "build\$Abi"
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$out = Join-Path $outDir 'vcam_writer'

Write-Host "[*] NDK = $Ndk"
Write-Host "[*] CC  = $cc"
Write-Host "[*] OUT = $out"

& $cc -O2 -Wall -Wextra -o $out $src
if ($LASTEXITCODE -ne 0) { throw "compile failed with exit code $LASTEXITCODE" }

$strip = Join-Path $bin 'llvm-strip.exe'
if (Test-Path -LiteralPath $strip) {
    & $strip $out 2>$null
}

$size = (Get-Item -LiteralPath $out).Length
Write-Host "[+] built $out ($size bytes)"
