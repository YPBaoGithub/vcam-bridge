Vcam 一键安装 / 恢复（Windows）
================================

本目录内容（APK 需自行构建后放进本目录）：
  install-vcam.bat / install-vcam.ps1   一键安装
  restore-vcam.bat / restore-vcam.ps1   一键恢复原状
  vcam-bridge.apk                        构建产物：发送端/接收端 App（两台设备都装它）
  vcam-lsposed.apk                       构建产物：LSPosed 模块 VcamHook

注意：本仓库不直接分发 APK——vcam-bridge.apk 内嵌厂商私有的外部相机 HAL 补丁，
公开再分发存在版权风险。请按仓库根 README 和 docs/PATCHING.md，从你自己的手机
提取并打补丁，构建出两个 APK 后放到本目录，再运行脚本。

前提：
  - 电脑已装 adb，手机已开启 USB 调试并在手机上允许本电脑调试。
  - root 设备已 root（本脚本会自动处理 APatch 的授权；Magisk/KernelSU
    需要在 root 管理器里手动允许 com.vcam.bridge 使用 root）。
  - root 设备已安装并激活 LSPosed（含 LSPosed 管理器）。
  - 本脚本不会自动修改 LSPosed 之外的系统；系统相机（小米相机）不支持。

一、一键安装
------------
双击 install-vcam.bat（或在 PowerShell 里运行 install-vcam.ps1）。
脚本做的事：
  1) 安装 vcam-bridge.apk、vcam-lsposed.apk，并授予相机权限；
  2) APatch 下自动把 com.vcam.bridge 加进 root 授权（写
     /data/adb/ap/package_config）；新安装的 App 首次启动时 APatch 可能覆盖
     这份授权，所以 APatch 下脚本会自动再重启并重写一次（共重启两次）；
  3) 自动配置 LSPosed：启用 VcamHook，作用域设为「所有第三方 App」
     （排除系统相机、vcam 自身、LSPosed 组件）；
  4) 重启手机；
  5) 重启后打印“接下来请这样做”。
可选参数：-Serial <序列号>（多台设备时）、-NoReboot（不自动重启）、
          -SkipLsposed（跳过 LSPosed 自动配置，改由你在管理器里手动做）。
需要修改 LSPosed 配置时会自动找电脑上的 Python；找不到时会提示你改为
在 LSPosed 管理器里手动启用 VcamHook 并勾选作用域，然后重启。

二、安装后：在 LSPosed 里的操作
------------------------------
1. 打开 LSPosed 管理器（应用列表里的 LSPosed，包名 org.lsposed.manager）。
2. 确认 VcamHook 已启用；作用域里已有所有第三方 App。
   要增减 App 就在这里调整；调整后重启该 App（必要时重启手机）。
3. 如果你用了 -SkipLsposed 或脚本提示没有 Python，则手动：
   启用 VcamHook → 作用域勾选目标 App → 重启手机。
4. 小米系统相机不支持本方案，保持物理前置（已从作用域排除）。

三、安装后：在应用里的操作
--------------------------
【root 设备（接收端）】
  打开 Vcam Bridge → 选「接收端（root）」→ 点「开始」。
  等到界面出现 setup finished rc=0 / 接收就绪 ...:8899，
  并显示 11 个相机、含 102。
  ★ 不要点「停止」：会关闭 102，App 会退回物理前置。

【设备1（发送端）】
  另一台手机安装同目录的 vcam-bridge.apk →
  打开 → 选「发送端（设备1）」→
  填 root 设备接收端界面上显示的 Wi-Fi IP，端口 8899 → 点「开始」。
  保持发送端 App 在前台；看到 connected / sent frame 即成功。

【使用】
  在 root 设备上打开微信等（已在 VcamHook 作用域内的）App，
  其前置相机即为设备1 的画面。

【重启手机后】
  重新打开 Vcam Bridge 接收端点一次「开始」即可；
  LSPosed 模块/作用域、root 授权不需要重做。

四、一键恢复原状
----------------
双击 restore-vcam.bat。它会：
  - 停止 external provider / writer，卸载 v4l2loopback，
    umount 补丁 HAL 与外部相机配置；
  - 从 LSPosed 配置中删除 VcamHook（模块 + 作用域）；
  - 卸载 com.vcam.bridge / com.vcam.lsposed / com.vcam.test；
  - 从 APatch 授权表删除 vcam 条目；
  - 清理 /data/local/tmp 下的 vcam 文件；
  - 重启手机，并打印检查结果（应只有原来的 10 个相机、没有 102）。
可选参数：-Serial <序列号>、-NoReboot。

注意：安装/恢复脚本都只操作 vcam 相关的内容，不会改动你其他的
LSPosed 模块、root 管理器或应用。只在自己拥有或已获明确授权的设备上
使用；采集他人摄像头在多数法域违法。
