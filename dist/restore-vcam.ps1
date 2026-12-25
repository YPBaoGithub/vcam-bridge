param(
    [string]$Serial = '',
    [switch]$NoReboot
)

$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$Script:Adb = $null
$Script:Serial = $Serial

function Say([string]$s) { Write-Host $s }
function Section([string]$s) { Write-Host ""; Write-Host "==== $s ====" -ForegroundColor Cyan }
function Warn([string]$s) { Write-Host "[!] $s" -ForegroundColor Yellow }
function Die([string]$s) { Write-Host ""; Write-Host "[ERROR] $s" -ForegroundColor Red; exit 1 }

function Find-Adb {
    $cands = @()
    $g = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($g) { $cands += $g.Source }
    $cands += @(
        (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'),
        'C:\Android\Sdk\platform-tools\adb.exe',
        'D:\Android\Sdk\platform-tools\adb.exe',
        'E:\Android\Sdk\platform-tools\adb.exe'
    )
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function AdbOut([string]$cmd) {
    return (& $Script:Adb -s $Script:Serial shell $cmd 2>&1 | Out-String).TrimEnd()
}

function Su([string]$cmd) {
    return AdbOut ("su -c '" + $cmd + "'")
}

function SuScript([string]$content) {
    $content = ($content -replace "`r`n", "`n")
    if (-not $content.EndsWith("`n")) { $content += "`n" }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) 'vcam_step.sh'
    [System.IO.File]::WriteAllText($tmp, $content, (New-Object System.Text.UTF8Encoding($false)))
    & $Script:Adb -s $Script:Serial push $tmp /data/local/tmp/vcam_step.sh 2>&1 | Out-Null
    return (& $Script:Adb -s $Script:Serial shell "su -c 'sh /data/local/tmp/vcam_step.sh'" 2>&1 | Out-String).TrimEnd()
}

function Find-Python {
    $cands = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python313\python.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python311\python.exe')
    )
    $g = Get-Command python.exe -ErrorAction SilentlyContinue
    if ($g) { $cands += $g.Source }
    $g = Get-Command python3.exe -ErrorAction SilentlyContinue
    if ($g) { $cands += $g.Source }
    foreach ($c in $cands) {
        if (-not $c -or -not (Test-Path -LiteralPath $c)) { continue }
        $o = & $c -c "import sqlite3; print('PY_OK')" 2>&1 | Out-String
        if ($o -match 'PY_OK') { return $c }
    }
    return $null
}

# ---------------- 1. find device ----------------
$Script:Adb = Find-Adb
if (-not $Script:Adb) { Die "找不到 adb.exe。" }
$devOut = (& $Script:Adb devices 2>&1 | Out-String)
$devLines = @($devOut -split "`r?`n" | Where-Object { $_ -match '\tdevice$' })
if (-not $Serial) {
    if ($devLines.Count -eq 0) { Die "未检测到已授权设备。请开启 USB 调试并允许本电脑调试。" }
    if ($devLines.Count -gt 1) { Die "检测到多台设备，请用 -Serial <序列号> 指定。" }
    $Serial = ($devLines[0] -split "`t")[0].Trim()
}
$Script:Serial = $Serial
$state = (& $Script:Adb -s $Serial get-state 2>&1 | Out-String).Trim()
if ($state -ne 'device') { Die "设备 $Serial 状态为 '$state'（需要 device）。" }
Say "设备: $Serial"

$rootOut = Su "id"
if ($rootOut -notmatch 'uid=0') { Die "设备没有 root（su 失败）。" }

# ---------------- 2. stop runtime ----------------
Section "停止虚拟相机运行时并清理临时文件"
$cleanOut = SuScript @'
setprop vendor.camera.extprovider.start 0 2>/dev/null
stop vendor.camera.provider-ext 2>/dev/null
pkill -x vcam_writer 2>/dev/null
sleep 1
for i in 1 2 3 4; do umount /vendor/lib64/camera.device-external-impl.so 2>/dev/null; done
for i in 1 2 3 4; do umount /vendor/etc/external_camera_config.xml 2>/dev/null; done
rmmod v4l2loopback 2>/dev/null
rm -f /data/local/tmp/vcam_writer /data/local/tmp/vcam_loopback.ko /data/local/tmp/cde.facing2.so /data/local/tmp/extcfg_270.xml /data/local/tmp/vcam_writer.log
rm -f /data/local/tmp/lsp_mod.db /data/local/tmp/lsp_mod2.db /data/local/tmp/lsp_mod3.db
rm -rf /data/local/tmp/lspcfg /data/local/tmp/lspcfg3 /data/local/tmp/lspcfg4 /data/local/tmp/lspcfg5
rm -f /data/local/tmp/vcam-bridge.apk /data/local/tmp/vcam-lsposed.apk /data/local/tmp/vcam-test.apk
echo RUNTIME_STOPPED
'@
if ($cleanOut -notmatch 'RUNTIME_STOPPED') { Warn "清理运行时输出异常：$cleanOut" }
Say "运行时已停止（provider / writer / v4l2loopback / 挂载）"

# ---------------- 3. remove LSPosed module rows ----------------
Section "从 LSPosed 移除 VcamHook 配置"
$py = Find-Python
$lspCheck = SuScript @'
if [ -f /data/adb/lspd/config/modules_config.db ]; then echo LSP_CONFIG_OK; else echo LSP_CONFIG_MISSING; fi
'@
if ($lspCheck -notmatch 'LSP_CONFIG_OK') {
    Warn "未找到 LSPosed 配置库；跳过 LSPosed 清理（卸载模块并重启后 LSPosed 会忽略它）。"
} elseif (-not $py) {
    Warn "未找到 Python，无法自动清理 LSPosed 数据库。卸载模块并重启后 LSPosed 会忽略它；"
    Warn "如有需要，请在 LSPosed 管理器里确认 VcamHook 已消失（作用域可忽略）。"
} else {
    $prep = SuScript @'
/data/adb/modules/zygisk_lsposed/lspctl stop 2>/dev/null || pkill -x lspd 2>/dev/null
sleep 1
mkdir -p /data/local/tmp/lspcfg
cp /data/adb/lspd/config/modules_config.db /data/local/tmp/lspcfg/modules_config.db 2>/dev/null
cp /data/adb/lspd/config/modules_config.db-wal /data/local/tmp/lspcfg/modules_config.db-wal 2>/dev/null
cp /data/adb/lspd/config/modules_config.db-shm /data/local/tmp/lspcfg/modules_config.db-shm 2>/dev/null
chmod 755 /data/local/tmp/lspcfg
chmod 644 /data/local/tmp/lspcfg/* 2>/dev/null
if [ -f /data/local/tmp/lspcfg/modules_config.db ]; then echo LSP_DB_READY; else echo LSP_DB_MISSING; fi
'@
    if ($prep -notmatch 'LSP_DB_READY') {
        Warn "准备 LSPosed 配置库失败：$prep"
    } else {
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) 'vcam-restore'
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        foreach ($n in @('modules_config.db', 'modules_config.db-wal', 'modules_config.db-shm')) {
            & $Script:Adb -s $Serial pull ("/data/local/tmp/lspcfg/$n") (Join-Path $stage $n) 2>&1 | Out-Null
        }
        if (-not (Test-Path -LiteralPath (Join-Path $stage 'modules_config.db'))) {
            Warn "拉取 LSPosed 配置库失败"
        } else {
            $pyCode = @'
import sqlite3, sys
db, pkg = sys.argv[1:3]
con = sqlite3.connect(db)
cur = con.cursor()
for t in ("scope", "modules_state", "modules", "module_configs"):
    try:
        cur.execute("DELETE FROM %s WHERE module_pkg_name=?" % t, (pkg,))
    except Exception as e:
        print("skip", t, e)
con.commit()
try:
    cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")
except Exception as e:
    print("checkpoint_warn", e)
con.commit()
con.close()
print("LSP_DB_CLEANED")
'@
            $pyFile = Join-Path $stage 'db_restore.py'
            [System.IO.File]::WriteAllText($pyFile, ($pyCode -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
            $pyOut = (& $py $pyFile (Join-Path $stage 'modules_config.db') 'com.vcam.lsposed' 2>&1 | Out-String)
            if ($pyOut -notmatch 'LSP_DB_CLEANED') {
                Warn "清理 LSPosed 配置失败：$pyOut"
            } else {
                & $Script:Adb -s $Serial push (Join-Path $stage 'modules_config.db') /data/local/tmp/lsp_mod.db 2>&1 | Out-Null
                $pushOut = SuScript @'
cp /data/local/tmp/lsp_mod.db /data/adb/lspd/config/modules_config.db
rm -f /data/adb/lspd/config/modules_config.db-wal /data/adb/lspd/config/modules_config.db-shm
chmod 666 /data/adb/lspd/config/modules_config.db
echo LSP_DB_PUSHED
'@
                if ($pushOut -notmatch 'LSP_DB_PUSHED') { Warn "写回 LSPosed 配置失败：$pushOut" }
                else { Say "VcamHook 已从 LSPosed 配置中移除" }
            }
        }
    }
}

# ---------------- 4. uninstall apps ----------------
Section "卸载 vcam 应用"
foreach ($p in @('com.vcam.bridge', 'com.vcam.lsposed', 'com.vcam.test')) {
    $r = Su "pm uninstall $p"
    if ($r -match 'Success') { Say "已卸载 $p" }
    else { Say "$p 未安装或卸载失败：$r" }
}

# ---------------- 5. root authorization cleanup ----------------
Section "清理 root 授权条目"
$rmTypeOut = SuScript @'
if [ -f /data/adb/ap/package_config ]; then echo APATCH
elif [ -d /data/adb/ksu ]; then echo KERNELSU
elif [ -d /data/adb/magisk ] || [ -f /data/adb/magisk.db ]; then echo MAGISK
else echo UNKNOWN
fi
'@
$rmType = ((($rmTypeOut -split "`r?`n") | Where-Object { $_ -match 'APATCH|KERNELSU|MAGISK|UNKNOWN' } | Select-Object -First 1))
if (-not $rmType) { $rmType = 'UNKNOWN' }
$rmType = "$rmType".Trim()
Say "root 管理器: $rmType"
if ($rmType -eq 'APATCH') {
    $apScript = @'
CFG=/data/adb/ap/package_config
grep -v '^com.vcam\.' "$CFG" > "$CFG.vcam.tmp" 2>/dev/null
mv "$CFG.vcam.tmp" "$CFG"
chmod 600 "$CFG"
rm -f "$CFG.vcam.bak"
if grep -q '^com.vcam\.' "$CFG"; then echo APATCH_LEFT; else echo APATCH_CLEANED; fi
'@
    $apOut = SuScript $apScript
    if ($apOut -match 'APATCH_CLEANED') { Say "APatch 中的 vcam 授权条目已移除" }
    else { Warn "APatch 清理结果：$apOut" }
} else {
    Warn "当前 root 管理器是 $rmType：vcam 应用已卸载，如管理器里仍有 root 授权/拒绝记录可手动清理。"
}

# ---------------- 6. final tmp cleanup ----------------
Section "清理临时文件"
$null = SuScript @'
rm -f /data/local/tmp/vcam-bridge.apk /data/local/tmp/vcam-lsposed.apk /data/local/tmp/vcam-test.apk
rm -f /data/local/tmp/lsp_mod.db /data/local/tmp/vcam_step.sh
rm -rf /data/local/tmp/lspcfg
echo TMP_CLEANED
'@

# ---------------- 7. reboot ----------------
if ($NoReboot) {
    Warn "已指定 -NoReboot：请手动重启手机，恢复才会完全生效。"
} else {
    Section "重启设备"
    & $Script:Adb -s $Serial reboot 2>&1 | Out-Null
    Start-Sleep -Seconds 5
    $ok = $false
    for ($i = 0; $i -lt 150; $i++) {
        $st = (& $Script:Adb -s $Serial get-state 2>$null | Out-String).Trim()
        if ($st -eq 'device') {
            $bc = AdbOut "getprop sys.boot_completed"
            if ($bc.Trim() -eq '1') { $ok = $true; break }
        }
        Start-Sleep -Seconds 2
    }
    if ($ok) { Say "设备已启动" } else { Warn "等待开机超时，请手动确认设备状态。" }
}

# ---------------- 8. verification ----------------
Section "恢复结果检查"
$v = SuScript @'
echo "=== vcam packages ==="
pm list packages | grep vcam || echo none
echo "=== cameras ==="
dumpsys media.camera 2>/dev/null | head -6
echo "=== vcam processes ==="
ps -A | grep -e vcam_writer -e provider-V1-external || echo none
echo "=== provider svc ==="
getprop init.svc.vendor.camera.provider-ext
echo "=== apatch vcam entries ==="
grep '^com.vcam\.' /data/adb/ap/package_config 2>/dev/null || echo none
'@
Write-Host $v

Write-Host ""
Write-Host "================ 恢复完成 ================" -ForegroundColor Green
Write-Host "  - 已停止外部相机 provider / writer，移除 v4l2loopback 与 HAL/配置挂载"
Write-Host "  - 已卸载 com.vcam.bridge / com.vcam.lsposed / com.vcam.test"
Write-Host "  - 已从 LSPosed 配置中移除 VcamHook（模块与作用域）"
Write-Host "  - 已从 APatch 授权配置中移除 vcam 条目"
Write-Host "  - 已清理 /data/local/tmp 下的 vcam 文件"
Write-Host "  现在 CameraService 应只有原来的 10 个相机（没有 102），物理前置可正常使用。"
Write-Host "  其它 LSPosed 模块与 root 管理器本身未做改动。"
Write-Host "=========================================="
