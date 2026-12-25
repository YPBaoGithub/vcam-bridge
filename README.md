# VCam Bridge

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![AI-assisted](https://img.shields.io/badge/AI--assisted-DeepSeek%20Harness-blue)](#ai-协助声明)

把**另一台 Android 手机的前置相机**，变成已 root 手机上的「系统前置相机」（相机 ID **102**）。
目标 App（微信、QQ 等 Camera2/CameraX 应用）完全以为自己在用本机前置。

> 参考设备：Xiaomi `23117RK66C`（`manet`），Android 16 / SDK 36，内核 GKI 6.1，arm64-v8a。
> 其它机型需要自行移植二进制补丁（见 [docs/PATCHING.md](docs/PATCHING.md)）。

**English TL;DR** — VCam Bridge is a two-phone Android virtual-camera prototype:
a sender app streams the front camera (Camera2 → NV21 → JPEG → TCP:8899), and a
rooted receiver loads a patched `v4l2loopback` + patched external camera HAL to
expose camera id `102`; an LSPosed module rewrites `getCameraIdList()` from
`"1"` to `"102"`. Tested on Xiaomi 23117RK66C (manet), Android 16 / GKI 6.1.
Vendor binaries are **not** shipped; patch your own. Use only on devices you own
or are explicitly authorized to modify. Built with AI assistance (see below).

---

## AI 协助声明

本项目的源码、构建/安装脚本、文档和调试过程，由 **AI 编码助手 DeepSeek Harness**（DeepSeek 模型）
在项目所有者 **LpXiaQR**（GitHub [@YPBaoGithub](https://github.com/YPBaoGithub)）的指导下协助完成；所有者提供了物理设备与
测试环境、授权了设备修改，并审阅了结果。AI 生成内容可能包含错误，使用前请自行审查。
详见 [AI_ASSISTANCE.md](AI_ASSISTANCE.md)。

## ⚠️ 合法与授权（请先读）

- **只用于你自己的设备**，或你已获得设备所有者**明确、知情同意**的设备。
- 未经同意采集他人摄像头画面，在绝大多数国家和地区都是违法的；本项目不鼓励也不支持此类用途。
- 本方案需要 root 与 LSPosed，可能影响设备保修、系统稳定性；刷入不匹配的内核模块可能导致无法开机。
- 网络流是**明文、无认证**的（见“安全与隐私”），不要暴露到公网。
- 本项目按“现状”提供，不附带任何担保；风险自负。

---

## 功能特性

- 设备1（发送端）：Camera2 前置 `YUV_420_888` → NV21 → JPEG（640×480），通过 TCP 推到 root 设备。
- root 设备（接收端）：加载补丁 `v4l2loopback`，用 `vcam_writer` 把 TCP 帧写入 `/dev/video2`；
  通过打补丁的外部相机 HAL 暴露相机 **102**（`LENS_FACING_FRONT`、`LIMITED`）。
- LSPosed 模块 **VcamHook**：把 `CameraManager.getCameraIdList()` 中的 `"1"` 替换为 `"102"`；
  102 不可用时自动保持物理前置。
- Android App 一键安装/恢复脚本（Windows）：安装 APK、APatch 授权、LSPosed 模块/作用域、重启。
- 支持同一局域网直连，也支持跨网络（Tailscale / ZeroTier / 端口转发，见下文）。
- 系统相机（小米相机）保持物理前置，不支持本方案；Camera1/NDK 应用也不在作用范围。

---

## 工作原理

```
 设备1（发送端）                                          root 设备（接收端）
┌──────────────────────────────┐          ┌────────────────────────────────────────┐
│ Camera2 前置  YUV_420_888     │          │ vcam_writer ──► /dev/video2            │
│   │ NV21 → JPEG (640×480)     │  TCP:8899│      ▲                                  │
│   ▼                           │─────────►│      │ 打补丁的 v4l2loopback.ko          │
│ TCP [u32 BE len][JPEG]        │  明文    │                                        │
└──────────────────────────────┘          │ 打补丁的 camera.device-external-impl.so│
                                          │      ▼                                  │
                                          │ external provider → 相机 ID 102        │
                                          │      ▼                                  │
                                          │ LSPosed VcamHook：                      │
                                          │ getCameraIdList() "1" → "102"           │
                                          │      ▼                                  │
                                          │ 微信 / QQ / CameraX App 看到“前置”      │
                                          └────────────────────────────────────────┘
```

1. **发送端**（`client/bridge`）：Camera2 打开物理前置，取 `YUV_420_888`，转 NV21 → JPEG（q70），
   以 `[u32 大端长度][JPEG]` 通过 TCP 发到 root 设备的 `8899`；断线每秒自动重连。
   发送端必须保持前台（切后台系统会收回相机）。
2. **接收端**（`client/bridge` 的 root 脚本）：把 `vcam_writer`、补丁 `v4l2loopback.ko`、
   补丁 HAL、`external_camera_config_270.xml` 推到 `/data/local/tmp`，然后：
   - `rmmod`/`insmod v4l2loopback max_buffers=4`；
   - 在**全局 mount namespace**（`su -M`）里 bind mount 补丁 HAL 到
     `/vendor/lib64/camera.device-external-impl.so`，并挂载外部相机配置；
   - 启动 `vcam_writer --daemon --device /dev/video2 --width 640 --height 480 --format mjpeg --input tcp:8899 --bind 0.0.0.0`；
   - 写属性 / 启动 `vendor.camera.provider-ext`，相机 **102** 出现。
   - writer 采用**最新连接优先**：同一时间只服务一个发送端，新连接会顶掉旧连接。
3. **v4l2loopback 补丁**：MJPEG 深度 32→16（`sizeimage` 1,228,800→614,400），
   以及绕过 `VIDIOC_DQBUF` 的 MAPPED 检查（允许跨进程的缓冲区交接）。
   writer 在枚举格式前先 `VIDIOC_STREAMON`，让 `ready_for_capture` 立即就绪。
4. **外部相机 HAL 补丁**：`LENS_FACING_EXTERNAL(2)`→`FRONT(0)`、
   `hardware level EXTERNAL(4)`→`LIMITED(0)`；配置 `<Orientation degree="270"/>`
   匹配发送端前置传感器。`hooks` 只在 `getCameraCharacteristics("102")` 成功时生效，
   可用性检查可避免在接收端未启动时影响 App。
5. **LSPosed VcamHook**（`client/lsposed`）：hook `CameraManager.getCameraIdList()`。
   若 102 存在，则把 `"1"` 换成 `"102"`（或追加 102），并打日志
   `camera list in <pkg>: [0,1] -> [0,102]`。跳过清单包含 vcam 自身、LSPosed、
   小米系统相机等（系统相机自己维护相机 ID 映射，替换后会 `cid=-1`，因此不支持）。
   每个进程用静态 `Set` 防止重复 hook。
6. **root 授权**：APatch 下写入 `/data/adb/ap/package_config`
   `com.vcam.bridge,0,1,<uid>,0,u:r:magisk:s0`。**新安装的 App 在首次启动时，APatch
   的包刷新可能覆盖这份授权**，所以一键脚本会在第一次重启后再授权并重启一次（共两次）。
   Magisk/KernelSU 需在 root 管理器里手动允许 `com.vcam.bridge`。
7. **持久化**：LSPosed 模块、作用域和 root 授权重启后保留；`v4l2loopback`、bind mount、
   writer、provider 属于运行时，重启后需要重新在 App 里点一次接收端「开始」。

更详细的设备勘测与设计说明见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) 和
[docs/FINDINGS](docs/COMPATIBILITY.md)。

---

## 环境要求

| 角色 | 要求 |
|---|---|
| root 设备（接收端） | Android 16 / 内核 GKI 6.1、arm64（参考机型 Xiaomi manet）；root（APatch / KernelSU / Magisk）；LSPosed 2.x；外部相机 provider；已移植补丁 |
| 发送端 | 任意支持 Camera2 的 Android 手机（参考：Android 16） |
| 电脑（构建/安装） | Windows + PowerShell 5.1+、adb、JDK 21、Android SDK（build-tools 36.1.0、platform android-36.1）、Android NDK（编译 writer）、Python 3（安装脚本/LSPosed DB 工具需要） |

> 一键安装脚本在 APatch 下自动授权 root；Magisk/KernelSU 需要在 root 管理器里手动允许
> `com.vcam.bridge`。系统相机（小米相机）保持物理前置；Camera1/NDK 应用不支持。

---

## 快速开始

> 仓库 **不附带** APK、打过补丁的厂商 HAL 和 `.ko`（版权/设备匹配原因）。
> 请先按 [docs/PATCHING.md](docs/PATCHING.md) 从你自己的设备生成这些文件，再构建。

1. 准备设备相关文件（详见 [docs/PATCHING.md](docs/PATCHING.md)）：
   - 编译 `vcam_writer` → `client/bridge/assets/bin/vcam_writer`
   - 给与内核匹配的 `v4l2loopback.ko` 打补丁 → `client/bridge/assets/patches/gki_v4l2loopback_fixed.ko`
   - 从自己设备提取 `camera.device-external-impl.so` 并打补丁 →
     `client/bridge/assets/patches/camera.device-external-impl.facing2.so`
   - `external_camera_config_270.xml` 仓库已带；方向需按发送端调整
2. 构建 APK（需要 JDK 21 + Android SDK）：
   ```powershell
   powershell client\bridge\build.ps1
   powershell client\lsposed\build.ps1
   ```
   产物：`client/bridge/build/vcam-bridge.apk`、`client/lsposed/build/vcam-lsposed.apk`。
3. 安装到 root 设备：
   - **一键**：把两个 APK 复制到 `dist/`，双击 `dist/install-vcam.bat`。
     它会安装 APK、写入 APatch 授权、自动配置 LSPosed（启用 VcamHook，作用域=所有第三方
     App），重启并打印下一步。APatch 下会重启两次（原因见上）。
   - **手动**：见 [docs/USAGE.md](docs/USAGE.md)。
4. **LSPosed 里**：确认 VcamHook 已启用；作用域包含你要的 App（脚本已自动勾选全部第三方
   App，可自行增减，改完重启该 App）。系统相机不要加入。
5. **应用里**：
   - root 设备：打开 Vcam Bridge → **接收端（root）** → **开始**。看到
     `setup finished rc=0` / 11 个相机 / 含 102。**不要点停止**。
   - 设备1：安装同一个 `vcam-bridge.apk` → **发送端（设备1）** → 填 root 设备的 IP
     （局域网 IP 或 Tailscale IP） → 端口 `8899` → **开始**，保持前台。
6. root 设备打开微信等目标 App，前置即设备1 画面。
7. 想恢复原状：双击 `dist/restore-vcam.bat`（或按 [docs/USAGE.md](docs/USAGE.md) 手动清理）。

重启 root 设备后：重新打开接收端点一次「开始」即可；LSPosed/root 授权无需重做。

---

## 跨网络 / 内网穿透（不在同一局域网）

VCam 发送端只是连接“root 设备的 TCP 8899”。设备1 不能直接访问 root 设备局域网 IP 时，
需要先把两台设备连到同一个二层/三层私网，或把 8899 端口转发出来。

### 推荐：私密组网（Tailscale / ZeroTier）

- **Tailscale**（推荐）：两台手机都安装 Tailscale，登录同一账号（同一 tailnet）。
  发送端填 root 设备的 Tailscale IP（通常 `100.x.y.z`），端口 `8899`。
  流量是 WireGuard 加密的，且只有你 tailnet 内的设备能访问。
- **ZeroTier**：两台设备加入同一个虚拟网络，用分配的虚拟 IP。

### 备选：TCP 端口转发（frp / ngrok / cloudflared 等）

在 root 设备侧把 `127.0.0.1:8899` 通过 frp/ngrok/cloudflared 等映射到公网地址，
发送端填映射后的公网 `host:port`。

> ⚠️ **安全警告**：VCam 的 TCP 流是**明文、无认证**的，任何能连到 8899 的人都可以
> 向 writer 推送帧。优先使用 Tailscale/ZeroTier；如果必须用公网隧道，请限制访问来源、
> 用完立即关闭，并明白流量会经过第三方。不要把 8899 直接暴露在公网 IP 上。
>
> 另外 root 设备接收端界面显示的是局域网 IP；跨网时请使用组网 IP 或隧道地址，
> 不要填运营商移动数据 IP（一般无法直连）。

带宽估算：约 20–30 KB/帧 × ~16 fps ≈ 3 Mbps 量级；跨网时两端上行/下行和隧道服务器
带宽都要有余量。

---

## 从源码构建

除 [快速开始](#快速开始) 的 APK 构建外，其余组件：

```powershell
# 1) 原生 writer（Android NDK）
powershell native\build.ps1 -Abi arm64-v8a
# 输出 native\build\arm64-v8a\vcam_writer

# 2) 设备补丁（在你自己提取的原始文件上）
python tools\patch_v4l2loopback.py v4l2loopback.ko client\bridge\assets\patches\gki_v4l2loopback_fixed.ko
python tools\patch_external_hal.py camera.device-external-impl.so client\bridge\assets\patches\camera.device-external-impl.facing2.so

# 3) APK
powershell client\bridge\build.ps1
powershell client\lsposed\build.ps1
```

- 构建脚本默认 `JDK 21`、build-tools `36.1.0`、platform `android-36.1`，可用参数覆盖
  （`-JavaHome`、`-AndroidSdk`、`-BuildTools`、`-Platform`）。
- bridge 的 `build.ps1` 会先检查 assets 是否齐全，并在缺失时指向
  [docs/PATCHING.md](docs/PATCHING.md)。
- 构建会产生本地 debug keystore（已被 `.gitignore` 忽略）；重新签名后旧版可能需卸载重装。

---

## 仓库结构

```
.
├── README.md
├── LICENSE                     MIT
├── AI_ASSISTANCE.md            AI 协助声明
├── docs/
│   ├── USAGE.md                完整安装/使用/排障手册
│   ├── PATCHING.md             设备端二进制补丁（HAL / v4l2loopback）
│   ├── ARCHITECTURE.md         设计细节与兼容性记录
│   ├── COMPATIBILITY.md        兼容性检查清单
│   └── CONSENT_AND_LEGAL.md    合法与知情同意
├── native/vcam_writer.c        接收端 TCP → v4l2loopback 写入器
├── host/relay.py               PC 端测试源（彩条）
├── client/bridge/              发送端/接收端 Android App
├── client/lsposed/             LSPosed 模块 VcamHook
├── client/testapp/             校验用测试 App
├── dist/                       一键安装/恢复脚本（APK 需自行构建放入）
├── tools/                      补丁脚本、LSPosed DB 辅助工具
├── scripts/                    手动开始/停止 writer 等辅助脚本
└── .gitignore
```

---

## 安全与隐私

- **明文、无认证**：`vcam_writer` 的 TCP 8899 不加密、不鉴权；只应在可信局域网或
  Tailscale/ZeroTier 等私密网络中使用。不要暴露到公网/公共 Wi-Fi。
- **只连你自己的设备**；发送端手机画面可能包含隐私，请管理好设备与网络。
- 本 App 不含遥测、广告或联网上传；所有数据只在两台设备之间传输。
- 安装会修改 LSPosed 作用域与 root 授权；一键恢复脚本可清理这些改动。
- 使用、传播与录制他人影像可能违法；请自行确认当地法律并取得同意。

---

## 已知限制与排障

| 现象 / 限制 | 原因与处理 |
|---|---|
| 系统相机（小米相机）前置仍是物理镜头 | 其内部自行维护相机 ID 映射，替换成 102 会 `cid=-1`；已故意跳过 |
| Camera1 / Camera2 NDK 应用不生效 | VcamHook 只 hook Java `CameraManager.getCameraIdList()`；CameraX/Java Camera2 可用 |
| 接收端停止后 App 又用物理前置 | 停止会让 102 消失，模块自动回退物理前置，属预期 |
| 重启后相机 102 没了 | 运行时（ko/挂载/writer/provider）不持久化，重新点接收端「开始」 |
| 重启后 APatch 不生效 | 新装 App 首次启动可能被 APatch 覆盖授权；运行一键脚本（会二次重启）或参考 docs/USAGE.md 手动授权 |
| 发送端切后台后画面停 | Android 收回相机；保持发送端前台（自动重连） |
| 接收端有 102 但 App 前置没变 | 确认 App 在 VcamHook 作用域内并重启了该 App；确认 LSPosed 中模块已启用；重启手机 |
| `Number of camera devices: 10`（没有 102） | 接收端没点开始 / provider 没启动；看 `/data/local/tmp/vcam_writer.log` |
| 写入 8899 无连接 | 检查两端网络（同一局域网或同一 tailnet）、root 设备 IP、端口 8899、发送端前台 |
| 不匹配的 `.ko` / 其它机型 | 会加载失败甚至影响启动；只用与内核匹配的模块，先备份，风险自负 |

常见问题与更详细的排障见 [docs/USAGE.md](docs/USAGE.md)。

---

## 许可与致谢

- **MIT**：本项目原创的源码、脚本和文档，见 [LICENSE](LICENSE)。
- **不随仓库分发**：厂商外部相机 HAL（专有）、AOSP GKI `v4l2loopback.ko`、
  以及打包了厂商 HAL 的 `vcam-bridge.apk`。你需要用自己的设备文件在本地生成。
- v4l2loopback（GPL-2.0）与 AOSP 外部相机 HAL（Apache-2.0）为各自独立项目；
  仅使用了补丁/接口信息，未在此再分发其源码或二进制。
- LSPosed 是独立项目，遵循其自身许可；本仓库只包含 VcamHook 模块与最小 Xposed API 存根。
- 感谢 Android Open Source Project、LSPosed、APatch 等开源项目。

## 贡献

欢迎 issue / PR。修改设备补丁时请附上设备型号、内核版本、原始文件哈希与打补丁后的
校验结果；**不要提交厂商 HAL、`.ko` 或打包了它们的 APK**。
