param(
    [string]$AndroidSdk = '',
    [string]$JavaHome = 'C:/Program Files/Java/jdk-21.0.10',
    [string]$BuildTools = '36.1.0',
    [string]$Platform = 'android-36.1',
    [int]$MinSdk = 24,
    [int]$TargetSdk = 36
)

$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot

if (-not $AndroidSdk) { $AndroidSdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$androidJar = Join-Path $AndroidSdk "platforms/$Platform/android.jar"
$bt = Join-Path $AndroidSdk "build-tools/$BuildTools"
$aapt2 = Join-Path $bt 'aapt2.exe'
$d8 = Join-Path $bt 'd8.bat'
$zipalign = Join-Path $bt 'zipalign.exe'
$apksigner = Join-Path $bt 'apksigner.bat'
$javac = Join-Path $JavaHome 'bin/javac.exe'
$keytool = Join-Path $JavaHome 'bin/keytool.exe'

foreach ($p in $androidJar, $aapt2, $d8, $zipalign, $apksigner, $javac, $keytool) {
    if (-not (Test-Path -LiteralPath $p)) { throw "missing: $p" }
}
$env:JAVA_HOME = $JavaHome

$build = Join-Path $here 'build'
$classes = Join-Path $build 'classes'
$dex = Join-Path $build 'dex'
New-Item -ItemType Directory -Force -Path $classes, $dex | Out-Null

# 1) javac
$src = Join-Path $here 'src/com/vcam/test/MainActivity.java'
& $javac -source 8 -target 8 -nowarn -bootclasspath $androidJar -classpath $androidJar -d $classes $src 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "javac failed ($LASTEXITCODE)" }

# 2) d8 -> classes.dex
$classFiles = @(Get-ChildItem -LiteralPath $classes -Recurse -Filter *.class | ForEach-Object { $_.FullName })
& $d8 --min-api $MinSdk --lib $androidJar --output $dex @classFiles 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "d8 failed ($LASTEXITCODE)" }
if (-not (Test-Path (Join-Path $dex 'classes.dex'))) { throw 'classes.dex not produced' }

# 3) aapt2 link (no resources; manifest + framework theme only)
$baseApk = Join-Path $build 'base.apk'
& $aapt2 link -o $baseApk --manifest (Join-Path $here 'AndroidManifest.xml') -I $androidJar `
    --min-sdk-version $MinSdk --target-sdk-version $TargetSdk --version-code 1 --version-name 1.0 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "aapt2 link failed ($LASTEXITCODE)" }

# 4) add classes.dex into apk (zip append via python)
$py = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python313\python.exe'
if (-not (Test-Path -LiteralPath $py)) {
    $g = Get-Command python.exe -ErrorAction SilentlyContinue
    if ($g) { $py = $g.Source }
}
if (-not (Test-Path -LiteralPath $py)) { throw 'python.exe not found; install Python 3 (needed for add_dex.py)' }
$addDex = Join-Path $here 'add_dex.py'
@'
import shutil, sys, zipfile
base, dex, out = sys.argv[1], sys.argv[2], sys.argv[3]
shutil.copyfile(base, out)
with zipfile.ZipFile(out, 'a', zipfile.ZIP_DEFLATED) as z:
    z.write(dex, 'classes.dex')
print('added', dex, '->', out)
'@ | Set-Content -LiteralPath $addDex -Encoding UTF8
$unsigned = Join-Path $build 'unsigned.apk'
& $py $addDex $baseApk (Join-Path $dex 'classes.dex') $unsigned 2>&1 | Out-String

# 5) zipalign
$aligned = Join-Path $build 'aligned.apk'
& $zipalign -f -p 4 $unsigned $aligned 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "zipalign failed ($LASTEXITCODE)" }

# 6) keystore + apksigner
$ks = Join-Path $build 'debug.keystore'
if (-not (Test-Path -LiteralPath $ks)) {
    & $keytool -genkeypair -keystore $ks -storepass android -alias androiddebugkey `
        -keypass android -keyalg RSA -keysize 2048 -validity 10000 `
        -dname 'CN=Android Debug,O=Android,C=US' 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "keytool failed ($LASTEXITCODE)" }
}
$outApk = Join-Path $build 'vcam-test.apk'
& $apksigner sign --ks $ks --ks-pass pass:android --key-pass pass:android --out $outApk $aligned 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw "apksigner failed ($LASTEXITCODE)" }
& $apksigner verify --print-certs $outApk 2>&1 | Out-String

Write-Host "[+] built: $outApk"
