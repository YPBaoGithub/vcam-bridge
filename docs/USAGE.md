# Vcam 完整使用说明（路线 A + VcamHook）

> 目标：把**设备1**的前置摄像头画面，经网络送到 **root 设备**，让 root 设备上的普通 App
> 以为它是**系统前置摄像头**。只能在**自己拥有或已获明确授权的设备**上使用。

---

## 0. 一句话流程

```
设备1（发送端 App） ──TCP 8899──▶ root 设备（接收端 App）
                                   └─ v4l2loopback → 外部相机 HAL → 系统相机 102
                                                                        │
                                      LSPosed 模块 VcamHook：把 App 看到的「前置 1」换成「102」
                                                                        ▼
                                                     微信 / QQ 等 App 的前置相机 = 设备1 画面
```

---

## 1. 组件清单

| 组件 | 位置 | 作用 |
|---|---|---|
| 发送端 App | `client/bridge/build/vcam-bridge.apk` | 设备1 上采集前置相机，TCP 发送 |
| 接收端 App | 同上（同一 APK，选「接收端」） | root 设备上一键装载虚拟相机 |
| LSPosed 模块 | `client/lsposed/build/vcam-lsposed.apk` | 把目标 App 的 `getCameraIdList()` 里 `1` 换成 `102` |
| 测试 App | `client/testapp/build/vcam-test.apk` | 验证用（自动选前置） |
| 补丁 v4l2loopback | 打进 bridge assets（`gki_v4l2loopback_fixed.ko`） | MJPEG depth 16 + 跳过 DQBUF MAPPED 检查 |
| 补丁 HAL | 打进 bridge assets（`camera.device-external-impl.facing2.so`） | 外部相机 102 报告 FRONT/LIMITED |
| 外部相机配置 | 打进 bridge assets（`external_camera_config_270.xml`） | sensor.orientation=270 |
| writer | 打进 bridge assets（`vcam_writer`） | 把 TCP 帧写进 `/dev/video2` |

---

## 2. 前置条件

**root 设备**（示例：Xiaomi `23117RK66C` / `manet`，Android 16，内核 6.1 GKI；其它机型需自行移植补丁）

- 已 root（示例为 **APatch**），且 **已授权 `com.vcam.bridge` 执行 su**。
  - APatch 不会给未授权 App 弹窗，直接 EACCES。需要 `/data/adb/ap/package_config` 里有：
    `com.vcam.bridge,0,1,<uid>,0,u:r:magisk:s0`（把 `<uid>` 换成实际 UID），改完**重启**。
  - 其它 root 管理器（Magisk/KernelSU）在其管理器里给 bridge 授权即可。
- 已装 **LSPosed 2.2.1**（示例 `zygisk_lsposed`，已连接 system server）。
- 已装 **VcamHook 模块** `com.vcam.lsposed`、启用，作用域已设置（示例：全部第三方 App，112 个）。
  - 设备上也有 LSPosed 管理器（`org.lsposed.manager`），可在界面里增减作用域。
- LSPosed 作用域里**不要**放：`com.vcam.bridge`（发送端会自己连自己）、`com.vcam.lsposed`、
  小米相机（`com.android.camera` 等，见 §7）。
- App 已获得 CAMERA 权限。

**设备1**（发送端）

- 能装 APK（Android 8.0+）、给 CAMERA 权限。
- 和 root 设备在**同一局域网**（或 root 设备开热点、设备1 连它）。
- 安装 bridge APK 即可，不需要 root / LSPosed。

**其它**

- 两台设备都要能联网（局域网），root 设备防火墙/热点不要隔离客户端。

---

## 3. 安装（新设备一次性）

### 3.1 安装 APK

普通安装即可；MIUI 的 `adb install` 若被拒可走 root `pm install`：

```powershell
adb push vcam-bridge.apk /data/local/tmp/vcam-bridge.apk
adb shell su -c 'pm install -r /data/local/tmp/vcam-bridge.apk'
adb shell su -c 'pm grant com.vcam.bridge android.permission.CAMERA'
```

LSPosed 模块同理：

```powershell
adb push vcam-lsposed.apk /data/local/tmp/vcam-lsposed.apk
adb shell su -c 'pm install -r /data/local/tmp/vcam-lsposed.apk'
```

### 3.2 授权 root（APatch）

```powershell
# 查看当前 uid
adb shell su -c 'dumpsys package com.vcam.bridge | grep -m1 userId'
# 编辑 /data/adb/ap/package_config，把 com.vcam.bridge 行改成：
# com.vcam.bridge,0,1,<uid>,0,u:r:magisk:s0
# 然后重启手机
```

### 3.3 启用 LSPosed 模块 + 作用域

1. 打开 LSPosed 管理器（`org.lsposed.manager`）→ 启用 **VcamHook** → 作用域勾选要用的 App
   （示例：配好了 112 个第三方 App）。
2. 改动作用域后**重启手机**最稳（至少重启目标 App）。

模块内置：
- 跳过名单：`com.vcam.bridge`、`com.vcam.lsposed`、`com.android.camera`、
  `com.android.cameraextensions`、`com.xiaomi.cameratools`、`com.xiaomi.cameramind`。
- 只有 102 真实存在时才替换，否则保留原列表（避免接收端没开时弄坏 App 前置）。
- 每个进程只 hook 一次。

> 示例中是通过直接改 LSPosed 的 SQLite（`/data/adb/lspd/config/modules_config.db` 的
> modules / modules_state / scope 三张表）配置的，脚本在 `tools/lsp_*.py`；随后重启。
> 日常优先用 LSPosed 管理器界面。

---

## 4. 日常使用步骤（每次开机后）

### 第 1 步：root 设备起「接收端」

1. 打开 **Vcam Bridge**。
2. 选 **接收端（root）**。
3. 点 **开始**。App 会自动（需要 root）：
   - 推送 writer / 补丁 ko / 补丁 HAL / 方向配置到 `/data/local/tmp`
   - 停旧 provider/writer，`rmmod` + `insmod` 补丁 v4l2loopback（`max_buffers=4`）
   - 在**全局 mount namespace**（`su -M`）里 bind mount 补丁 HAL 与方向配置
   - 启动 writer，监听 `0.0.0.0:8899`
   - 启动 external provider → **相机 102** 出现
4. 看到 `[*] setup finished rc=0` / `接收就绪: 发送端请连接 <IP>:8899` 即成功。
   界面里还会显示 `Number of camera devices: 11`、`listening on 0.0.0.0:8899`。

> ⚠️ **不要点「停止」**：停止会关闭 provider + writer，相机 102 会消失，App 会退回物理前置
> （这是保护逻辑，不是故障）。要恢复再点「开始」。

### 第 2 步：设备1 起「发送端」

1. 打开 **Vcam Bridge**（设备1）。
2. 选 **发送端（设备1）**。
3. 「接收端 IP」填**接收端**显示的局域网 IP（例如 `192.168.x.x`；不要填 `10.x` 的移动数据 IP），
   端口 `8899`。
4. 点 **开始**。应看到：
   ```
   发送端: 连接 <ip>:8899
   connected to <ip>:8899
   using front camera id 1 at 640x480
   camera 1 streaming
   sent frame, <N> bytes
   ```
5. **保持 App 在前台**（切后台系统会收回相机，画面停止；发送端会自动重连，回到前台后继续）。

### 第 2.5 步：不在同一局域网（跨网）

如果设备1和 root 设备不在同一个 Wi-Fi/局域网，直接填 `192.168.x.x` 是连不上的，需要先组网或做端口转发。**推荐用私密组网（Tailscale / ZeroTier）**：

- **Tailscale**：两台手机都安装 Tailscale 并登录同一账号（同一 tailnet）。发送端的「接收端 IP」填 root 设备的 Tailscale IP（通常是 `100.x.y.z`），端口仍是 `8899`。流量走 WireGuard 加密，且只有你的 tailnet 能访问。
- **ZeroTier**：同理，两台设备加入同一个虚拟网络，用分配的虚拟 IP。
- **端口转发工具**（frp / ngrok / cloudflared 等）：把 root 设备的 TCP `8899` 映射到公网地址，发送端填映射后的地址和端口。

> ⚠️ VCam 的 TCP 流本身是**明文、无认证**的。使用公网隧道时，任何知道该地址/端口的人都能向 8899 推帧；请优先使用 Tailscale/ZeroTier 这类带访问控制的组网，或至少给隧道加访问限制。更多说明见仓库根 README 的「跨网络 / 内网穿透」。
### 第 3 步：在 root 设备上使用目标 App

- 打开微信 / QQ 等（已在 VcamHook 作用域内的 App），其**前置相机**应显示设备1 的画面。
- 其它 App 要用：在 LSPosed 管理器里把该 App 加入 VcamHook 作用域，重启该 App。
- 注意：**米家/小米相机**等系统相机不在支持范围（见 §7）。

### 第 4 步：停止与恢复

- 接收端 **停止**：关闭 provider + writer → 102 消失 → App 回到物理前置。
- 完整恢复（不想再用了）：
  1. 接收端点「停止」；
  2. LSPosed 管理器里停用 **VcamHook** 模块（或移除作用域）；
  3. 重启手机。
  4. 此时物理前置照常可用，系统里不再有 102。
- 重启手机后：**LSPosed 模块/作用域、APatch 授权会保留；运行时部分（v4l2loopback/挂载/writer/provider）
  需要重新打开 bridge 接收端点一次「开始」。**

---

## 5. 当前这台机器的状态（示例）

```
vcam_writer：监听 0.0.0.0:8899，已收到发送端帧（约 20–30 KB/帧）
external provider：running
CameraService：11 个设备，含 "102"
LSPosed：5 模块 / 已连接，VcamHook 作用域 112 个第三方 App
APatch：com.vcam.bridge,0,1,<uid>,0,u:r:magisk:s0
Wi-Fi IP：192.168.x.x
```

诊断命令：

```powershell
adb shell su -c 'ps -A | grep -e vcam_writer -e provider-V1-external'
adb shell su -c 'dumpsys media.camera | head -8'          # 应看到 11 个设备、102
adb shell su -c 'tail -8 /data/local/tmp/vcam_writer.log'  # 应看到 client connected / frame
adb shell su -c 'cat /data/adb/modules/zygisk_lsposed/lspctl status' 2>$null # 或直接调 lspctl
adb shell su -c 'logcat -d | grep VcamHook'                 # 应看到目标包 [0,1] -> [0,102]
```

正常日志示例：

```
VcamHook: camera list in com.tencent.mm: [0, 1] -> [0, 102]
```

---

## 6. 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| App 前置还是物理相机 | ① 接收端没开/点了停止 → 102 不存在（看 dumpsys 是否 11 个设备）；② App 不在 VcamHook 作用域；③ App 走 Camera1 或 Camera2 NDK（hook 只覆盖 Camera2 Java API）；④ App 是小米系统相机（故意跳过） |
| 还是彩条 | 以前是本 PC 测试 relay 抢了 writer 的唯一连接位；现在 relay 已移除、writer 改成“新连接优先”。确认 writer 日志里有来自发送端的 `client connected` 且帧约 20KB（彩条约 7.6KB 不再使用） |
| 发送端显示 connected 但 102 不动 | 看发送端是否在前台（切后台相机被回收）；是否两台设备在同一局域网；IP 是否填成移动数据 IP；writer 日志是否有帧 |
| 102 时有时无 / 重连 | 接收端重复点了「开始」会重启 writer/provider，发送端会自动重连；稍等即可 |
| 系统相机切前置失败/闪退 | 这是已知不兼容（小米相机自有 camera-id 映射）。模块已跳过它，正常不会再注入；若你把模块作用域手动加回去也不会生效 |
| 重启手机后失效 | 需要重新打开 bridge 接收端点「开始」；LSPosed/APatch 配置不用重做 |
| 某个 App 明显异常 | 在 LSPosed 管理器里把它从 VcamHook 作用域移出并重启该 App |

---

## 7. 限制与注意

- **仅 Camera2 Java API** 的 App 有效；CameraX 走 Camera2，可用；Camera1、Camera2 NDK 不覆盖。
- **小米系统相机不支持**：它用自己的 camera-id 映射，把 `1` 换成 `102` 后切前置会 `cid=-1` 退出；
  已加入跳过名单并移出作用域，它继续用物理前置。
- 发送端**必须前台**；同机（发送和接收在一台手机上）不能同时看别的 App。
- writer 一次只服务一个发送端，但已改 **新连接优先**（新连上的踢掉旧的）。
- 方向固定假设 source 前置 `sensor.orientation=270`（示例机型物理前置即 270）；来源设备不同可能需要调整
  `external_camera_config_270.xml` 里的 degree。
- 网络是**无认证明文 TCP 8899**，只放可信局域网；不要暴露到公网。任何能连到 8899 的设备都能推帧。
- 补丁 v4l2loopback / HAL 只适配示例机型（**GKI 6.1 + manet**）；换机型需重新移植。
- 重启后运行时状态需要接收端重做；LSPosed 模块、作用域、APatch 授权是持久的。
- 仅限本人设备或明确授权的设备；采集他人摄像头在多数法域违法。

---

## 8. 构建（可选）

```powershell
# writer（NDK；设置 ANDROID_NDK_HOME 或传 -Ndk）
powershell native\build.ps1 -Abi arm64-v8a
# bridge APK（会把 writer/补丁打进 assets；先复制到 ASCII 临时目录再 aapt2）
cd client\bridge ; powershell -ExecutionPolicy Bypass -File build.ps1
# LSPosed 模块
cd client\lsposed ; powershell -ExecutionPolicy Bypass -File build.ps1
# 测试 App
cd client\testapp ; powershell -ExecutionPolicy Bypass -File build.ps1
```

说明：
- 构建脚本自动使用固定 keystore（`client/bridge/debug.keystore`、`client/lsposed/debug.keystore`），
  所以后续可直接 `pm install -r` 覆盖安装。
- aapt2 在含中文的路径下可能打不开 assets 目录，所以 bridge/lsposed 的 build.ps1 会先复制到
  `%TEMP%` 下的 ASCII 目录再构建。
- `host/relay.py` 只是 PC 彩条测试源，**不要和真实发送端同时用**（现在 writer 新连接优先，
  但没必要引入第二个源）。
