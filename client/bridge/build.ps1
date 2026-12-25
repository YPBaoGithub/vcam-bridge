param(
    [string]$AndroidSdk = '',
    [string]$JavaHome = 'C:/Program Files/Java/jdk-21.0.10',
    [string]$BuildTools = '36.1.0',
    [string]$Platform = 'android-36.1',
    [int]$MinSdk = 26,
    [int]$TargetSdk = 36
)

$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot

$missingAssets = @()
foreach ($rel in @(
    'assets/bin/vcam_writer',
    'assets/patches/gki_v4l2loopback_fixed.ko',
    'assets/patches/camera.device-external-impl.facing2.so',
    'assets/patches/external_camera_config_270.xml')) {
    if (-not (Test-Path -LiteralPath (Join-Path $here $rel))) { $missingAssets += $rel }
}
if ($missingAssets.Count -gt 0) {
    throw ("missing bridge assets: " + $missingAssets -join ', ' + " -- see docs/PATCHING.md; put them under client/bridge/ first")
}

if (-not $AndroidSdk) { $AndroidSdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$androidJar = Join-Path $AndroidSdk "platforms/$Platform/android.jar"
$bt = Join-Path $AndroidSdk "build-tools/$BuildTools"
$aapt2 = Join-Path $bt 'aapt2.exe'
$d8 = Join-Path $bt 'd8.bat'
$zipalign = Join-Path $bt 'zipalign.exe'
$apksigner = Join-Path $bt 'apksigner.bat'
$javac = Join-Path $JavaHome 'bin/javac.exe'
$keytool = Join-Path $JavaHome 'bin/keytool.exe'
$env:JAVA_HOME = $JavaHome

# aapt2 cannot open non-ASCII asset directories on this host, so stage to ASCII temp.
$stage = Join-Path $env:TEMP 'vcam-bridge-build'
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item -Path (Join-Path $here 'src') -Destination $stage -Recurse -Force
Copy-Item -Path (Join-Path $here 'assets') -Destination $stage -Recurse -Force
Copy-Item -LiteralPath (Join-Path $here 'AndroidManifest.xml') -Destination $stage -Force
Copy-Item -LiteralPath (Join-Path $here 'add_dex.py') -Destination $stage -Force

$build = Join-Path $stage 'build'
$classes = Join-Path $build 'classes'
$dex = Join-Path $build 'dex'
New-Item -ItemType Directory -Force -Path $build, $classes, $dex | Out-Null

$srcFiles = @(Get-ChildItem -LiteralPath (Join-Path $stage 'src') -Recurse -Filter *.java | ForEach-Object { $_.FullName })
& $javac -source 8 -target 8 -nowarn -bootclasspath $androidJar -classpath $androidJar -d $classes @srcFiles 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw 'javac failed' }

$classFiles = @(Get-ChildItem -LiteralPath $classes -Recurse -Filter *.class | ForEach-Object { $_.FullName })
& $d8 --min-api $MinSdk --lib $androidJar --output $dex @classFiles 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw 'd8 failed' }

$baseApk = Join-Path $build 'base.apk'
& $aapt2 link -o $baseApk --manifest (Join-Path $stage 'AndroidManifest.xml') -I $androidJar `
    -A (Join-Path $stage 'assets') --min-sdk-version $MinSdk --target-sdk-version $TargetSdk `
    --version-code 2 --version-name 1.0 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw 'aapt2 link failed' }

$py = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python313\python.exe'
if (-not (Test-Path -LiteralPath $py)) {
    $g = Get-Command python.exe -ErrorAction SilentlyContinue
    if ($g) { $py = $g.Source }
}
if (-not (Test-Path -LiteralPath $py)) { throw 'python.exe not found; install Python 3 (needed for add_dex.py)' }
$unsigned = Join-Path $build 'unsigned.apk'
& $py (Join-Path $stage 'add_dex.py') $baseApk (Join-Path $dex 'classes.dex') $unsigned 2>&1 | Out-String

$aligned = Join-Path $build 'aligned.apk'
& $zipalign -f -p 4 $unsigned $aligned 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw 'zipalign failed' }

$ks = Join-Path $here 'debug.keystore'
if (-not (Test-Path -LiteralPath $ks)) {
    & $keytool -genkeypair -keystore $ks -storepass android -alias androiddebugkey `
        -keypass android -keyalg RSA -keysize 2048 -validity 10000 `
        -dname 'CN=Android Debug,O=Android,C=US' 2>&1 | Out-String
}
$outApk = Join-Path $build 'vcam-bridge.apk'
& $apksigner sign --ks $ks --ks-pass pass:android --key-pass pass:android --out $outApk $aligned 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw 'apksigner failed' }
& $apksigner verify --print-certs $outApk 2>&1 | Out-String

New-Item -ItemType Directory -Force -Path (Join-Path $here 'build') | Out-Null
Copy-Item -LiteralPath $outApk -Destination (Join-Path $here 'build/vcam-bridge.apk') -Force
Write-Host "[+] built: $(Join-Path $here 'build/vcam-bridge.apk')"
