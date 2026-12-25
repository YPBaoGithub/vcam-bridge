# 架构（路线 A）

## 1. 目标

让 Android 的摄像头栈把「一路外部视频」当成一颗系统摄像头（前置），
使普通 App（相机、微信、视频通话）在无感知的情况下读到这路画面，并能随时切回物理摄像头。

## 2. 分层与职责

| 层 | 组件 | 职责 |
|---|---|---|
| 帧源 | `host/relay.py` | 产生或转发定长裸帧（YUYV/NV12），通过 TCP 发到手机 |
| 通道 | `adb forward tcp:8899 tcp:8899` | 把 PC 的 127.0.0.1:8899 转发到手机的 127.0.0.1:8899 |
| 写入器 | `native/vcam_writer.c`（`/data/local/tmp/vcam_writer`） | 监听 127.0.0.1:8899，读满一帧就写一次 `/dev/videoN` |
| 虚拟设备 | `v4l2loopback.ko` | 内核模块，提供 `/dev/videoN` 回环输出设备 |
| 设备层 | Android 外部摄像头 HAL / 打补丁的 HAL | 把 `/dev/videoN` 枚举成一颗 CAMERA |
| 系统层 | CameraService | 把该摄像头暴露给 App |

## 3. 为什么用 `write()` 而不是 mmap 队列

v4l2loopback 的 output 端支持 `write(2)` 逐帧写入（每次写一帧即为一帧），
实现简单、无缓冲区同步复杂度，适合本项目这种「固定帧长、单向灌流」的场景。
帧率由上游（relay / pattern 模式）控制。

## 4. 帧格式选择

- **YUYV (V4L2_PIX_FMT_YUYV)**：外部 UVC 摄像头 HAL 最常见支持的格式，默认选它。
- **NV12 (V4L2_PIX_FMT_NV12)**：Android 摄像头常用格式，若 HAL 支持可尝试。
- 实际能否被 HAL 接受，取决于 `probe` 结果与 HAL 的 `ENUM_FMT`；两者都实现，命令行可切换。

> **实测（示例机型）**：该机外部摄像头 HAL 的 `kSupportedFourCCs` 只有 `V4L2_PIX_FMT_MJPEG`；
> YUYV/NV12 会被过滤，导致 `input format list is empty`。因此路线 A 实际必须用 **MJPEG**
> （v4l2loopback 支持 compressed 格式），写入变长 JPEG 帧（4 字节大端长度前缀）。

## 5. 关键步骤：让 CameraService 看到 `/dev/videoN`

这是路线 A 里最不确定的一环，取决于机型：

1. **设备自带外部摄像头 HAL**（很多机型有 `android.hardware.camera.external`）：
   它通常只枚举 **USB(UVC)** 设备；需确认是否接受非 UVC 的 v4l2loopback 设备。
   常见做法是打补丁放宽设备过滤，或让 loopback 设备满足 HAL 的检查条件。
2. **无外部摄像头 HAL**：需要自定义/包装 Camera HAL（路线 B 的活），成本高。
3. **SELinux**：`/dev/videoN` 的访问、模块加载、HAL 的文件访问都受策略约束；
   测试阶段可临时 `setenforce 0` 验证，长期用需补 `sepolicy` 规则或 Magisk 模块。

## 6. 组件边界（重要）

- 本仓库**仅含查看端**（帧源中继 → 虚拟设备 → 系统摄像头）。
- 来源设备（`device 1`）的采集软件、授权与合法性**不在本仓库**；
  接入前必须确认来源设备是自有设备或已获机主明确同意。
- 不实现：隐蔽运行、隐藏图标、规避检测、未授权远程访问他人设备。

## 7. 切换逻辑（规划）

- 启用：加载 `v4l2loopback.ko` → 启动 writer → HAL 枚举到新摄像头。
- 停用：停 writer → 卸载模块（或写 `del_all` 参数）→ 恢复到物理摄像头。
- 关闭时务必保留物理前置仍可用，避免影响正常使用。
