# 设备端二进制补丁（PATCHING）

VCam Bridge 的“虚拟相机 102”依赖两处针对特定设备的二进制补丁，以及一个相机配置文件：

| 文件 | 来源 | 是否随仓库分发 |
|---|---|---|
| `gki_v4l2loopback_fixed.ko` | 与设备内核匹配的 AOSP GKI `v4l2loopback.ko` | 否（GPL/体积；且需匹配内核） |
| `camera.device-external-impl.facing2.so` | 设备自带的 `/vendor/lib64/camera.device-external-impl.so` | **否（厂商私有，禁止再分发）** |
| `external_camera_config_270.xml` | 本仓库 `client/bridge/assets/patches/` | 是 |
| `vcam_writer` | 本仓库 `native/vcam_writer.c` 编译 | 否（构建产物） |

本文说明如何在自己的设备上生成这些文件。**只操作你自己的、已获明确授权的设备。**
本仓库的 MIT 许可只覆盖我们原创的代码/脚本/文档，不覆盖厂商文件或第三方 GPL 组件。

## 0. 适用性

已验证参考设备：

- Xiaomi `23117RK66C` / 代号 `manet`，Android 16（SDK 36），内核 GKI 6.1，arm64-v8a；
- 外部相机 HAL：`/vendor/lib64/camera.device-external-impl.so`，603,832 字节；
- root：APatch + LSPosed 2.2.1（其它 root / LSPosed 版本理论上可用，需要自行验证）。

换机型时：HAL 补丁偏移、相机配置方向、v4l2loopback 模块通常都要重新适配。
`tools/patch_*.py` 会先校验指令字节/哈希，不匹配就拒绝打补丁。

---

## 1. v4l2loopback.ko

使用**与你的内核版本完全匹配**的 AOSP GKI 预编译 `v4l2loopback.ko`（GKI 6.1 分支）。
本仓库不附带 `.ko`。

已验证的输入（AOSP GKI 6.1 预编译）：

- 大小：763,192 字节
- SHA-256：`39C12305654E4898FEA4E8CDCB897A719EF1D8A80D9450504223808242B28D68`

打补丁：

```powershell
python tools/patch_v4l2loopback.py path\to\v4l2loopback.ko client\bridge\assets\patches\gki_v4l2loopback_fixed.ko
```

补丁内容（针对该构建）：

1. **MJPEG `sizeimage`**：`formats[]` 里 `MJPG` 条目的 `depth` 从 `0x20` 改成 `0x10`
   （文件偏移 `0x813c`），使 640×480 的 `sizeimage` 从 1,228,800 变为 614,400，
   匹配发送端 JPEG 帧和外接相机 HAL 的缓冲区大小。
2. **`VIDIOC_DQBUF` 的 MAPPED 检查**：文件偏移 `0x6080` 的
   `tbnz`（`0x37000889`）改为 `b`（`0x14000044`），跳过“非 MAPPED 且无用户
   缓冲区就返回 EFAULT”的分支。VCam 的 writer 与外部 HAL 是不同进程，需要允许
   这种缓冲区交接。

输出 SHA-256（对上述已验证输入）：
`DECDCF196F0FAFF2BDCFA7801E9A533E8677C2DFCA6E2F32ED4E78A0706033F9`

接收端 App 启动 writer 时会执行：

```sh
insmod /data/local/tmp/vcam_loopback.ko max_buffers=4
```

为什么用 `max_buffers=4`：外部相机 HAL 会同时持有多个缓冲区；默认值 2 不够。
为什么需要 `VIDIOC_STREAMON`：writer 在第一次取帧之前就调用 `VIDIOC_STREAMON`
（`VIDEO_OUTPUT`），让 `ready_for_capture` 立即为真；否则 HAL 在枚举格式时会卡住。

`v4l2loopback` 本身是 **GPL-2.0**；如果你分发打过补丁的 `.ko`，请自行满足 GPL
的源码提供义务。VCam Bridge 不附带该模块及其源码。

---

## 2. camera.device-external-impl.so（厂商 HAL）

从**你自己的设备**提取（需要 root）：

```sh
adb shell su -c 'cp /vendor/lib64/camera.device-external-impl.so /data/local/tmp/'
adb pull /data/local/tmp/camera.device-external-impl.so
```

已验证的输入（Xiaomi manet / Android 16 / arm64）：

- 大小：603,832 字节
- SHA-256：`658F0F6D8BBA40375A42616EEA657F64D62816C3086765DA2473E423B0B1D1D2`

打补丁：

```powershell
python tools/patch_external_hal.py camera.device-external-impl.so client\bridge\assets\patches\camera.device-external-impl.facing2.so
```

补丁内容：

| 文件偏移 | 原指令 | 改为 | 作用 |
|---|---|---|---|
| `0x4ccc0` | `mov w8, #2`（`0x52800048`） | `mov w8, #0`（`0x52800008`） | `LENS_FACING_EXTERNAL` → `LENS_FACING_FRONT` |
| `0x4c7c0` | `mov w8, #4`（`0x52800088`） | `mov w8, #0`（`0x52800008`） | `INFO_SUPPORTED_HARDWARE_LEVEL_EXTERNAL` → `LIMITED`（系统相机相关限制） |

输出 SHA-256（对上述已验证输入）：
`75B84C6003669A3C6A426D387A8A20856C982341C81D612D33B5F1A74E38EDB7`

> ⚠️ 厂商 HAL 是专有二进制。**不要把它、也不要把它打包进 APK 后公开分发**；
> 它只应存在于你自己的设备/本地构建中。本仓库的 `.gitignore` 已排除
> `client/bridge/assets/patches/*.so` 和 `*.apk`。

---

## 3. external_camera_config_270.xml

文件在 `client/bridge/assets/patches/external_camera_config_270.xml`，接收端启动时会
把它 bind mount 到 `/vendor/etc/external_camera_config.xml`。它来自设备原有外部相机
配置，主要改动是 `<Orientation degree="270"/>`。

- 方向必须匹配**发送端**摄像头传感器的实际方向（本方案参考设备的前置为 270）。
  如果发送端方向不同，改这个值（0/90/180/270）。
- 注意是 **属性** `degree="270"`，不是元素文本；解析器只读第一个
  `<Orientation>` 元素，配置文件里只保留一个。

---

## 4. 编译 vcam_writer

需要 Android NDK（示例 API 30，arm64-v8a）：

```powershell
powershell native\build.ps1 -Abi arm64-v8a
# 输出：native\build\arm64-v8a\vcam_writer
```

然后复制到 `client/bridge/assets/bin/vcam_writer`。

接收端实际使用的参数（App 自动执行）：

```
vcam_writer --daemon --device /dev/video2 --width 640 --height 480 \
            --format mjpeg --input tcp:8899 --bind 0.0.0.0
```

---

## 5. 组装与构建 APK

把三个文件放到 bridge 的 assets 下：

```
client/bridge/assets/bin/vcam_writer
client/bridge/assets/patches/gki_v4l2loopback_fixed.ko
client/bridge/assets/patches/camera.device-external-impl.facing2.so
client/bridge/assets/patches/external_camera_config_270.xml   （仓库已带）
```

然后（需要 JDK 21 + Android SDK build-tools 36 / platform android-36.1，详见 README）：

```powershell
powershell client\bridge\build.ps1
powershell client\lsposed\build.ps1
```

产物：

- `client/bridge/build/vcam-bridge.apk`（发送端/接收端 App）
- `client/lsposed/build/vcam-lsposed.apk`（VcamHook 模块）

把这两个 APK 放进 `dist/` 后即可用 `dist/install-vcam.bat` 一键安装
（或按 `docs/USAGE.md` 手动安装）。

`build.ps1` 会检查 assets 是否齐全，缺失时会报错并指向本文档。

---

## 6. 验证

装好并重启后，在 root 设备打开 Vcam Bridge 接收端点“开始”，然后：

```sh
adb shell su -c 'dumpsys media.camera | head -8'
# 期望：Number of camera devices: 11，并包含 102

adb shell su -c 'ps -A | grep -e vcam_writer -e provider-V1-external'
adb shell su -c 'tail -8 /data/local/tmp/vcam_writer.log'
```

LSPosed 日志里，目标 App（如微信）应出现：

```
VcamHook: camera list in com.tencent.mm: [0, 1] -> [0, 102]
```

---

## 7. 回滚

- 重启后，v4l2loopback 与 bind mount 都会消失（运行时部分）。
- 接收端“停止”会停 provider/writer 并移除运行时；`dist/restore-vcam.bat` 会完整清理
  APK、LSPosed 配置、APatch 授权等，见 README。
- 你本地保存的原始 `v4l2loopback.ko` / `camera.device-external-impl.so` 请自己备份。
