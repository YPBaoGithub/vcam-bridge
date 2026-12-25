# 兼容性检查清单

运行 `scripts/probe-device.ps1` 后，对照本清单逐项判断。目标机型需**同时**满足下面几项。

## 1. Root

- [ ] 有可用的 root：Magisk / KernelSU / APatch，且 `su -c id` 返回 `uid=0`。
- 探针会打印 `/data/adb/magisk`、`/data/adb/ksu`、`/data/adb/ap`、`/data/adb/modules` 是否存在。

## 2. 内核模块能力

- [ ] `CONFIG_MODULES=y`（否则无法加载外部 `.ko`；若为 `=n`，路线 A 基本不可行）。
- [ ] 内核版本/vermagic 明确：`uname -r`。
- [ ] 能编译/找到与内核完全匹配的 `v4l2loopback.ko`：
  - 需要对应厂商内核源码或社区同版本模块；
  - 需要匹配的 `CONFIG_*` 与 `vermagic`。
- 注意：部分新机 `CONFIG_MODULES=n`、或模块签名强制，会导致无法加载第三方模块。

## 3. v4l2loopback

- [ ] 加载后出现 `/dev/videoN`。
- [ ] `v4l2-ctl -d /dev/videoN --list-formats-out` 能看到 YUYV / NV12（若装了 `v4l2-ctl`）。
- [ ] 探针中 `grep v4l2loopback /proc/modules` 有输出（说明已加载）。

> 说明：v4l2loopback 不是 UVC 设备。能否被系统摄像头栈认到，取决于第 5 项。

## 4. 动态分区与放置方式

- [ ] `/vendor`、`/system` 通常只读（EROFS）且为动态分区。
- 想放 `.ko` 或改 HAL，一般需要通过 **Magisk 模块**（overlay 到 `/vendor` 或 `/system`）实现。
- 探针会打印 `mount` 里 `/system`、`/vendor`、`/data` 的挂载方式。

## 5. 摄像头栈识别虚拟设备

这是路线 A 的核心判定项，按机型分三种情况：

- **A1 有外部摄像头 HAL，且接受非 UVC 的 v4l2 设备** → 直接可用，最理想。
- **A2 有外部摄像头 HAL，但只认 USB/UVC** → 需给 HAL 打过滤补丁（改判定逻辑），或想办法让设备以 UVC 身份出现。
- **A3 没有外部摄像头 HAL** → 需要自定义 Camera HAL，工作量陡增。

探针重点输出：

- `getprop | grep -Ei 'camera|uvc|external'`
- `/vendor/lib64/hw`、`/vendor/lib/hw` 下的 `camera*` 库
- `/vendor/bin`、`/vendor/etc/init` 下与 camera / external 相关的服务
- `dumpsys media.camera` 里的 `Number of camera devices` / camera id 列表

## 6. SELinux 与验证顺序

- [ ] 记录 `getenforce` 结果（Enforcing / Permissive）。
- 验证阶段建议：先 `setenforce 0` 快速验证机制是否通，再补策略。
- 长期方案：为 HAL / writer / 模块加载补 `sepolicy`（或通过 Magisk 模块的 `sepolicy.rule`）。
- 注意：改成 Permissive 会降低整机安全性，仅用于测试，不作为长期方案。

## 7. 常见失败点

| 现象 | 可能原因 |
|---|---|
| `insmod` 失败 `Exec format error` / `Invalid module format` | vermagic / 内核版本不匹配，或模块未签名 |
| `/dev/videoN` 不出现 | 模块加载失败、参数不对、权限/SELinux 拒绝 |
| 相机 App 看不到新相机 | HAL 过滤掉非 UVC；或 HAL 服务未运行；或 SELinux 拒绝 |
| 能看到相机但黑屏 | 像素格式不匹配、帧长不对、HAL 不支持该 fourcc |
| 物理前置消失 | 切换逻辑问题 / HAL 被替换后异常，需要能快速恢复 |
