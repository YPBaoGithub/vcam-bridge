param(
    [string]$Serial = '',
    [switch]$NoReboot,
    [switch]$SkipLsposed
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

# Run a (multi-line) root shell script on the device, avoiding all host/device quoting problems.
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
if (-not $Script:Adb) {
    Die "找不到 adb.exe。请安装 Android SDK Platform-Tools，并把 adb 加入 PATH（或放到常见 SDK 目录）。"
}
Write-Host "adb: $($Script:Adb)"

$devOut = (& $Script:Adb devices 2>&1 | Out-String)
$devLines = @($devOut -split "`r?`n" | Where-Object { $_ -match '\tdevice$' })
if (-not $Serial) {
    if ($devLines.Count -eq 0) {
        Die "未检测到已授权设备。请开启手机 USB 调试，并在手机上允许本电脑调试后重试。"
    }
    if ($devLines.Count -gt 1) {
        Die "检测到多台设备，请用 -Serial <序列号> 指定。"
    }
    $Serial = ($devLines[0] -split "`t")[0].Trim()
}
$Script:Serial = $Serial
$state = (& $Script:Adb -s $Serial get-state 2>&1 | Out-String).Trim()
if ($state -ne 'device') { Die "设备 $Serial 状态为 '$state'（需要 device）。" }
Say "设备: $Serial"

$rootOut = Su "id"
if ($rootOut -notmatch 'uid=0') {
    Die "设备没有 root（su 失败：$rootOut）。本方案需要 root：APatch / KernelSU / Magisk。"
}

$lspCheck = SuScript @'
if [ -f /data/adb/lspd/config/modules_config.db ]; then echo LSP_CONFIG_OK; else echo LSP_CONFIG_MISSING; fi
'@
if ($lspCheck -notmatch 'LSP_CONFIG_OK') {
    Die "未找到 LSPosed 配置（/data/adb/lspd/config）。请先安装并激活 LSPosed，再运行本脚本。"
}

$bridgeApk = Join-Path $here 'vcam-bridge.apk'
$moduleApk = Join-Path $here 'vcam-lsposed.apk'
if (-not (Test-Path -LiteralPath $bridgeApk)) { Die "同目录缺少 vcam-bridge.apk" }
if (-not (Test-Path -LiteralPath $moduleApk)) { Die "同目录缺少 vcam-lsposed.apk" }

# ---------------- 2. install bridge ----------------
Section "安装 Vcam Bridge"
& $Script:Adb -s $Serial push $bridgeApk /data/local/tmp/vcam-bridge.apk 2>&1 | Out-Null
$r = Su "pm install -r /data/local/tmp/vcam-bridge.apk"
if ($r -notmatch 'Success') {
    if ($r -match 'INSTALL_FAILED_UPDATE_INCOMPATIBLE') {
        Warn "已存在不同签名的旧版，先卸载再安装。"
        $null = Su "pm uninstall com.vcam.bridge"
        $r = Su "pm install /data/local/tmp/vcam-bridge.apk"
    }
}
if ($r -notmatch 'Success') { Die "安装 Vcam Bridge 失败：$r" }
$null = Su "pm grant com.vcam.bridge android.permission.CAMERA"
$uidOut = SuScript @'
pm list packages -U | grep com.vcam.bridge
'@
$bridgeUid = $null
if ($uidOut -match 'uid:(\d+)') { $bridgeUid = $Matches[1] }
if (-not $bridgeUid) { Die "无法获取 com.vcam.bridge 的 UID：$uidOut" }
Say "Vcam Bridge 已安装，UID=$bridgeUid"

# ---------------- 3. install LSPosed module ----------------
Section "安装 VcamHook 模块"
& $Script:Adb -s $Serial push $moduleApk /data/local/tmp/vcam-lsposed.apk 2>&1 | Out-Null
$r = Su "pm install -r /data/local/tmp/vcam-lsposed.apk"
if ($r -notmatch 'Success') {
    if ($r -match 'INSTALL_FAILED_UPDATE_INCOMPATIBLE') {
        Warn "已存在不同签名的旧版，先卸载再安装。"
        $null = Su "pm uninstall com.vcam.lsposed"
        $r = Su "pm install /data/local/tmp/vcam-lsposed.apk"
    }
}
if ($r -notmatch 'Success') { Die "安装 VcamHook 失败：$r" }
$modPath = (Su "pm path com.vcam.lsposed") -replace '^package:', ''
$modPath = $modPath.Trim()
if (-not $modPath) { Die "无法获取 VcamHook APK 路径" }
Say "VcamHook 已安装"

# ---------------- 4. root authorization ----------------
Section "配置 root 授权"
$rmTypeOut = SuScript @'
if [ -f /data/adb/ap/package_config ]; then echo APATCH
elif [ -d /data/adb/ksu ]; then echo KERNELSU
elif [ -d /data/adb/magisk ] || [ -f /data/adb/magisk.db ]; then echo MAGISK
else echo UNKNOWN
fi
'@
$rmType = (($rmTypeOut -split "`r?`n") | Where-Object { $_ -match 'APATCH|KERNELSU|MAGISK|UNKNOWN' } | Select-Object -First 1)
if (-not $rmType) { $rmType = 'UNKNOWN' }
$rmType = "$rmType".Trim()
Say "root 管理器: $rmType"
if ($rmType -eq 'APATCH') {
    $apScript = @'
CFG=/data/adb/ap/package_config
cp -f "$CFG" "$CFG.vcam.bak" 2>/dev/null
grep -v '^com.vcam.bridge,' "$CFG" > "$CFG.vcam.tmp"
echo "com.vcam.bridge,0,1,__UID__,0,u:r:magisk:s0" >> "$CFG.vcam.tmp"
mv "$CFG.vcam.tmp" "$CFG"
chmod 600 "$CFG"
grep '^com.vcam.bridge,' "$CFG"
'@
    $apScript = $apScript.Replace('__UID__', $bridgeUid)
    $apOut = SuScript $apScript
    if ($apOut -notmatch ("com\.vcam\.bridge,0,1," + [regex]::Escape($bridgeUid))) {
        Die "写入 APatch 授权失败：$apOut"
    }
    Say "APatch 授权已写入；新安装的 App 首次启动时可能被 APatch 的包刷新覆盖，脚本会在第一次重启后再写一次"
} else {
    Warn "当前 root 管理器是 $rmType，无法自动授权。请在 root 管理器里允许 com.vcam.bridge 使用 root（接收端需要它）。"
}

# ---------------- 5. LSPosed module + scope ----------------
if ($SkipLsposed) {
    Warn "已指定 -SkipLsposed：跳过 LSPosed 自动配置。请在 LSPosed 管理器里手动启用 VcamHook 并设置作用域后重启。"
} else {
    Section "配置 LSPosed：启用模块 + 作用域"
    $py = Find-Python
    if (-not $py) {
        Warn "未找到 Python，无法自动修改 LSPosed 配置。"
        Warn "请手动：打开 LSPosed 管理器 → 启用 VcamHook → 作用域勾选目标 App → 重启手机。"
    } else {
        Say "Python: $py"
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
        if ($prep -notmatch 'LSP_DB_READY') { Die "准备 LSPosed 配置库失败：$prep" }

        $stage = Join-Path ([System.IO.Path]::GetTempPath()) 'vcam-install'
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        foreach ($n in @('modules_config.db', 'modules_config.db-wal', 'modules_config.db-shm')) {
            & $Script:Adb -s $Serial pull ("/data/local/tmp/lspcfg/$n") (Join-Path $stage $n) 2>&1 | Out-Null
        }
        if (-not (Test-Path -LiteralPath (Join-Path $stage 'modules_config.db'))) { Die "拉取 LSPosed 配置库失败" }

        $scopeOut = SuScript @'
pm list packages -3 | sed 's/^package://'
'@
        $exclude = @('com.vcam.bridge', 'com.vcam.lsposed', 'org.lsposed.manager', 'org.lsposed.daemon')
        $targets = @(
            $scopeOut -split "`r?`n" |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ -and ($_ -notin $exclude) -and ($_ -match '^[A-Za-z0-9_.]+$') } |
                Sort-Object -Unique
        )
        $scopeFile = Join-Path $stage 'scopes.txt'
        $targets | Set-Content -LiteralPath $scopeFile -Encoding ASCII

        $pyCode = @'
import sqlite3, sys
db, pkg, apk, scopes_file = sys.argv[1:5]
scopes = [l.strip() for l in open(scopes_file, 'r', encoding='ascii') if l.strip()]
con = sqlite3.connect(db)
cur = con.cursor()
cur.execute("INSERT OR REPLACE INTO modules(module_pkg_name, apk_path) VALUES(?,?)", (pkg, apk))
cur.execute("INSERT OR REPLACE INTO modules_state(module_pkg_name,user_id,enabled,scope_request_blocked) VALUES(?,?,?,?)", (pkg, 0, 1, 0))
cur.execute("DELETE FROM scope WHERE module_pkg_name=?", (pkg,))
for s in scopes:
    cur.execute("INSERT OR REPLACE INTO scope(module_pkg_name,app_pkg_name,user_id) VALUES(?,?,?)", (pkg, s, 0))
con.commit()
try:
    cur.execute("PRAGMA wal_checkpoint(TRUNCATE)")
except Exception as e:
    print("checkpoint_warn", e)
con.commit()
con.close()
print("LSP_DB_UPDATED scopes=%d" % len(scopes))
'@
        $pyFile = Join-Path $stage 'db_install.py'
        [System.IO.File]::WriteAllText($pyFile, ($pyCode -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
        $pyOut = (& $py $pyFile (Join-Path $stage 'modules_config.db') 'com.vcam.lsposed' $modPath $scopeFile 2>&1 | Out-String)
        if ($pyOut -notmatch 'LSP_DB_UPDATED') { Die "修改 LSPosed 配置失败：$pyOut" }
        Say "LSPosed 配置已写入（作用域 $($targets.Count) 个第三方 App）"

        & $Script:Adb -s $Serial push (Join-Path $stage 'modules_config.db') /data/local/tmp/lsp_mod.db 2>&1 | Out-Null
        $pushOut = SuScript @'
cp /data/local/tmp/lsp_mod.db /data/adb/lspd/config/modules_config.db
rm -f /data/adb/lspd/config/modules_config.db-wal /data/adb/lspd/config/modules_config.db-shm
chmod 666 /data/adb/lspd/config/modules_config.db
echo LSP_DB_PUSHED
'@
        if ($pushOut -notmatch 'LSP_DB_PUSHED') { Die "写回 LSPosed 配置失败：$pushOut" }
    }
}

# ---------------- 6. clean old runtime ----------------
Section "清理旧运行时（重启后由接收端 App 重新加载）"
$cleanOut = SuScript @'
setprop vendor.camera.extprovider.start 0 2>/dev/null
stop vendor.camera.provider-ext 2>/dev/null
pkill -x vcam_writer 2>/dev/null
sleep 1
for i in 1 2 3; do umount /vendor/lib64/camera.device-external-impl.so 2>/dev/null; done
for i in 1 2 3; do umount /vendor/etc/external_camera_config.xml 2>/dev/null; done
rmmod v4l2loopback 2>/dev/null
rm -f /data/local/tmp/vcam_writer /data/local/tmp/vcam_loopback.ko /data/local/tmp/cde.facing2.so /data/local/tmp/extcfg_270.xml /data/local/tmp/vcam_writer.log /data/local/tmp/lsp_mod.db
rm -rf /data/local/tmp/lspcfg
echo RUNTIME_CLEANED
'@
if ($cleanOut -notmatch 'RUNTIME_CLEANED') { Warn "清理旧运行时输出异常：$cleanOut" }
Say "旧运行时已清理"

# ---------------- 7. reboot ----------------
if ($NoReboot) {
    Warn "已指定 -NoReboot：请手动重启手机，LSPosed / APatch 配置才会生效。"
} else {
    Section "重启设备以生效"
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

# APatch: a freshly installed app can have its authorization overwritten by
# APatch's package-list refresh during first boot/launch. Re-write the allow
# entry after the first boot and reboot once more, then verify.
if ($rmType -eq 'APATCH' -and -not $NoReboot) {
    Section "APatch 二次授权（新安装 App 首次启动可能覆盖提前写入的授权）"
    $apScript2 = @'
CFG=/data/adb/ap/package_config
grep -v '^com.vcam.bridge,' "$CFG" > "$CFG.vcam.tmp"
echo "com.vcam.bridge,0,1,__UID__,0,u:r:magisk:s0" >> "$CFG.vcam.tmp"
mv "$CFG.vcam.tmp" "$CFG"
chmod 600 "$CFG"
grep '^com.vcam.bridge,' "$CFG"
'@
    $apScript2 = $apScript2.Replace('__UID__', $bridgeUid)
    $apOut2 = SuScript $apScript2
    if ($apOut2 -notmatch ("com\.vcam\.bridge,0,1," + [regex]::Escape($bridgeUid))) {
        Warn "APatch 授权重写失败：$apOut2"
    } else {
        Say "APatch 授权已重写，重启以生效"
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
        $want = "com.vcam.bridge,0,1,$bridgeUid,0,u:r:magisk:s0"
        $chk = SuScript @'
grep '^com.vcam.bridge,' /data/adb/ap/package_config 2>/dev/null || echo NO_LINE
'@
        if ($chk -match [regex]::Escape($want)) { Say "APatch 授权已确认生效" }
        else { Warn "APatch 授权未生效：$chk（请重新运行本脚本，或在 APatch 管理器里手动允许）" }
    }
}
if ($rmType -eq 'APATCH' -and $NoReboot) {
    Warn "指定了 -NoReboot：新安装的 App 首次启动时 APatch 可能覆盖授权；重启后请再运行一次本脚本，或手动把 /data/adb/ap/package_config 里 com.vcam.bridge 行改成 0,1,<uid>,0,u:r:magisk:s0 并重启。"
}

# ---------------- 8. status + next steps ----------------
Section "安装结果"
Write-Host ""
Write-Host "================ 接下来请这样做 ================" -ForegroundColor Green
Write-Host "【LSPosed】"
Write-Host "  1. 打开 LSPosed 管理器（应用里叫 LSPosed，包名 org.lsposed.manager）。"
Write-Host "  2. 模块页应看到 VcamHook 已启用；作用域已自动设为『所有第三方 App』"
Write-Host "     （不包含系统相机与 vcam 自身）。需要增减 App 可在作用域里调整，"
Write-Host "     改完重启该 App；必要时重启手机。"
Write-Host "  3. 如果前面提示『未找到 Python』或『-SkipLsposed』，则需要手动："
Write-Host "     启用 VcamHook → 作用域勾选目标 App → 重启手机。"
Write-Host "  4. 小米系统相机不支持本方案（它仍使用物理前置）。"
Write-Host ""
Write-Host "【root 设备（本机）】"
Write-Host "  1. 打开 Vcam Bridge → 选择『接收端（root）』→ 点『开始』。"
Write-Host "  2. 等界面出现 setup finished rc=0 / 接收就绪 ...:8899，"
Write-Host "     并显示 11 个相机、含 102。"
Write-Host "  3. 不要点『停止』——那会关闭 102 并退回物理前置。"
Write-Host ""
Write-Host "【设备1（另一台手机）】"
Write-Host "  1. 安装同一个 vcam-bridge.apk（脚本同目录里有）。"
Write-Host "  2. 打开 → 选『发送端（设备1）』。"
Write-Host "  3. 填 root 设备接收端显示的 Wi-Fi IP（如 192.168.x.x），端口 8899，点『开始』。"
Write-Host "  4. 保持发送端 App 在前台；看到 connected / sent frame 即成功。"
Write-Host ""
Write-Host "【使用】在 root 设备打开微信等已加入作用域的 App，前置相机就是设备1 画面。"
Write-Host "【重启后】重新打开 Vcam Bridge 接收端点一次『开始』即可（LSPosed/root 授权不用重做）。"
Write-Host "【恢复原状】运行 restore-vcam.bat。"
Write-Host "================================================"
