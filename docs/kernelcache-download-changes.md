# Kernelcache 下载改动说明（相对上游 huami1314/Facet）

日期：2026-12-29
分支：`fix/kernelcache-download-sdk26`（本地 fork：`umonaca/Facet`）
当前代码提交：`15ef372 fix: harden exact-build kernelcache download`
上游基线：`huami1314/Facet` `main` @ `06df506`

本文说明这个分支相对上游 Facet 改了什么、为什么这样改，以及这些改动的依据和边界。

---

## 1. 上游、个人 fork 和 SDK 边界

需要区分以下项目/范围：

| 项目 | 位置 | 说明 |
| --- | --- | --- |
| 原版 Facet | `huami1314/Facet` | 当前仓库 `origin`，基线 commit `06df506` |
| 个人 Facet fork | <https://github.com/umonaca/Facet> | 本次改动的归属 fork（尚未配置 Git remote） |
| 原版 Terminus | <https://github.com/Revealer-team/Terminus> | Facet vendored 基线 `ab98ffe`；官方只面向 iOS 27 SDK |
| 个人 Terminus 适配 | <https://github.com/umonaca/Terminus>（本地 HEAD `739abca`） | 改善不同网络/下载环境和手机兼容性的个人适配，不属于官方 Terminus |

关于 SDK：

- 上游 huami1314 的 CI 在 `.github/workflows/build.yml` 使用 `runs-on: xcode-27`，对应 iOS 27 SDK。
- 本机环境是 Xcode 26.3 / iPhoneOS 26.2 SDK。
- `sources/krw/krw_sdk_compat.h` 来自个人 Terminus 适配（`739abca`），**不在官方 Terminus 中**；它只服务于旧 SDK/本地构建兼容。之后给上游开 PR 时，应把这个文件及 `krw_internal.h` 中的 import 单独剥离。
- 按本次要求，`Sources/Terminus/VENDORED.md` 保持与上游 `06df506` 完全一致，未做修改。

本次代码 diff（不含本文档）：9 个文件，约 `+659 / -45`。

---

## 2. 问题背景

在手机上点击内核控制台“初始化内核读写”时，Facet 报：

```text
could not download the exact-build kernelcache
```

原有 Facet 下载路径的主要限制：

1. `krw.m` 的 `downloadKernelcacheToURL:machine:build:` 要求 `hw.target` 存在；为空就直接报下载不可用。
2. 只调用 `grab_kernelcache_for(...)`，内部只使用 `getFirmwareURLFor(...)` 返回的第一个链接。该链接失败后没有候选重试，也没有在下载前校验 IPSW 的 `BuildManifest.plist` 是否匹配当前设备和精确 build。
3. `partial` 的 `_getMetadata` 要求 HEAD 返回 200 且 `Accept-Ranges` 必须严格等于 `bytes`；部分 CDN 边缘/代理会省略该头或 HEAD 行为不一致。旧实现没有 Range 探测回退、短读检查，超时也较短。
4. `libgrabkernel2` / `partial` 的诊断日志在非 DEBUG 构建中不会进入 `Terminus.log`，失败时难以判断是哪个候选、哪个阶段失败。
5. Facet 的 vendored KRW 源码按 iOS 27 的 `HOST_VM_INFO64` 布局做静态断言（0x1a0 字节 / 0x68 words），在 iOS 26 SDK 下编译失败。

---

## 3. 具体改动

### 3.1 `partial`：CDN 差异与 Range 请求加固

文件：`Sources/Terminus/third_party/partial/src/partial.m`

- NSURLSession 超时从 60s / 180s 调整为 90s / 300s，同步等待从 185s 调整为 305s，给较弱网络/代理更多时间。
- `_getBytesInRange:error:` 校验实际返回长度必须等于请求长度；不一致时返回 `Short range response` 错误，避免上层读取不完整或越界。
- `_getMetadata`：
  - HEAD 仍作为首选；
  - `Accept-Ranges` 视为可选：只有明确声明不是 `bytes` 时才认为 HEAD 元数据不可用；
  - HEAD 失败、状态非 200、大小未知/为 0、或 `Accept-Ranges` 明确不支持时，回退到 `_probeRangeSupportAndSize`；
- 新增 `_probeRangeSupportAndSize`：发送 `Range: bytes=0-0` 的 GET 请求，要求返回 HTTP 206，并从 `Content-Range` 的 `/total` 解析文件总大小，同时验证 CDN 真正支持分段读取。

依据：个人 Terminus 适配 `739abca` 已把 `Accept-Ranges` 从强制检查放宽为可选；本分支在此基础上补上 HEAD 元数据不完整时的 Range 探测、超时和短读保护。

### 3.2 `libgrabkernel2`：日志 hook

文件：

- `Sources/Terminus/third_party/libgrabkernel2/include/utils.h`
- `Sources/Terminus/third_party/libgrabkernel2/src/utils.m`
- `Sources/Terminus/third_party/partial/include/partial_private.h`

改动：

- 新增 `GrabLogLine(NSString *line)` 和 `GrabSetLogBlock(void (^block)(NSString *line))`；
- 用锁保护全局 block；读取 block 后释放锁再调用，避免重入死锁；
- 去掉末尾换行；没有设置 block 时仍输出到 stdout，保持独立使用时的行为；
- `LOG(fmt, ...)` 改为通过 `GrabLogLine` 输出并带 `libgrabkernel2: ` 前缀；
- `partial_private.h` 的 `log(...)` 改为通过 `GrabLogLine` 输出并带 `partial: ` 前缀，不再只在 DEBUG 编译时才有日志。

依据：原先 release 构建下载失败时，`partial`/`libgrabkernel2` 内部信息不会进入 Facet 的 `Terminus.log`，无法定位 CDN 差异或具体候选失败阶段。现在 `krw.m` 在下载期间把日志接到 `[self emit:]`，测试日志可完整显示候选、manifest 和下载结果。

### 3.3 `libgrabkernel2`：动态候选发现与精确 build 校验

文件：

- `Sources/Terminus/third_party/libgrabkernel2/include/grabkernel.h`
- `Sources/Terminus/third_party/libgrabkernel2/src/grabkernel.m`

新增/公开接口：

- `grab_kernelcache_from_url(boardConfig, firmwareURL, outPath)`：从显式 restore IPSW URL 下载 kernelcache（来自个人 Terminus 适配的同名接口思路）；
- `grab_kernelcache_board_for_machine(machine)`：`hw.target` 隐藏时，从设备元数据查 board；
- `grab_kernelcache_firmware_candidates(osStr, build, machine, manualIPSWURL)`：返回该设备/该 build 的所有候选固件；
- `grab_kernelcache_inspect_ipsw(firmwareURL, isOTA, machine, build, knownBoard, errorMessage)`：下载前读取并校验 `BuildManifest.plist`，返回解析出的 board/build/product version。

候选收集顺序（全部基于运行时 machine/build，不写死设备表）：

1. 原有 `getFirmwareURLFor(osStr, build, machine, &isOTA)`；
2. AppleDB：`https://api.appledb.dev/ios/<os>;<build>.json`
   - 只取 `ipsw` / `ota` 类型；
   - 跳过带 `prerequisiteBuild` 的 OTA；
   - `deviceMap` 必须包含当前 machine；
   - 只取 `active` 且非 Apple 开发者认证域名的链接；
   - 有 IPSW 链接时优先 IPSW，没有时才使用 OTA 链接；
3. ipsw.me：`https://api.ipsw.me/v4/device/<machine>?type=ipsw`，匹配 `buildid == build`；
4. 可选的手动 IPSW URL（接口保留，本次 Facet 调用传 `nil`）；
5. 每个 URL 额外生成逗号与 `%2C` 两种路径变体，并按出现顺序去重。

`BuildManifest.plist` 校验（`GrabResolveManifest`）：

- OTA 使用 `AssetData/boot/BuildManifest.plist`，IPSW 使用 `BuildManifest.plist`；
- 若存在 `ProductBuildVersion`，必须严格等于当前运行 build；
- 若存在 `SupportedProductTypes`，必须包含当前 machine；
- 从非 `Research` 的 `BuildIdentities.Info.DeviceClass` 收集候选 board：
  - `knownBoard`（`hw.target` 或元数据推导值）存在且匹配时使用它；
  - 否则仅当候选唯一时使用该值；
  - 多个候选且无法匹配时拒绝该候选，避免下错其他设备的 kernelcache。

下载与校验：

- non-OTA 使用 `grab_kernelcache_from_url`，OTA 使用 `download_kernelcache_for(..., true, ...)`；
- 文件小于 1 MiB 视为失败并删除；
- 成功后设置不参与 iCloud 备份，并输出字节数；
- 全部候选失败时保持原有日志 `KASLR kernelcache download failed`，上层仍返回原有错误 `could not download the exact-build kernelcache`。

依据：

- 个人 Terminus 适配 `739abca` 在 `krw.m` 中加入了 `KRWKernelcacheDownloadFallback` 表（含 `iPhone18,3/24A446`、`iPhone19,2/24A446` 等固定条目）、大小/SHA-256 校验和显式 URL 回退。
- 本分支不照搬固定设备表，而是按“不写死当前设备型号”的要求，把相同思路推广为：运行时设备信息 + AppleDB/ipsw.me 元数据 + BuildManifest 校验。`grab_kernelcache_from_url` 接口来自个人 Terminus 适配；动态候选、manifest 校验和 `GrabResolveManifest` 是本分支新增泛化。

### 3.4 `krw.m`：候选逐个尝试与日志接入

文件：`Sources/Terminus/sources/krw/krw.m`（并新增 `#import "utils.h"`）

- `downloadKernelcacheToURL:machine:build:` 现在负责安装/清理 `GrabSetLogBlock`，把 `libgrabkernel2` 和 `partial` 的日志送入 `emit:`；
- 实际工作移到 `performKernelcacheDownloadToURL:machine:build:`：
  - 优先使用 `hw.target`；
  - 若为空，调用 `grab_kernelcache_board_for_machine(machine)` 推导 board，并记录日志；
  - 生成候选后逐个尝试；
  - 每个候选先调用 `grab_kernelcache_inspect_ipsw`，失败记录拒绝原因，成功记录 manifest 的 build/version/board；
  - 下载时按候选类型选择 `download_kernelcache_for`（OTA）或 `grab_kernelcache_from_url`（IPSW）；
  - 成功后校验大小 ≥ 1 MiB、排除备份并返回；失败则删除半成品并继续下一个候选；
  - 保留原有 `KASLR ...` 日志风格和最终错误文案。

依据：

- 个人 Terminus 适配 `739abca` 的做法是在 `downloadKernelcacheToURL` 中：原有 `grab_kernelcache_for` 失败后，使用固定 fallback URL 调 `grab_kernelcache_from_url`，再按固定大小/SHA 验证。
- 本分支把单次回退改为多候选循环，并在下载前增加 manifest 精确匹配检查，这样对任何设备/版本都可通过运行时元数据工作，而不依赖新增设备表。

### 3.5 SDK 26 编译兼容（本地分支专用）

文件：

- `Sources/Terminus/sources/krw/krw_sdk_compat.h`（新增）
- `Sources/Terminus/sources/krw/krw_internal.h`（新增 `#import "krw_sdk_compat.h"`）

内容：

- 当 `__IPHONE_OS_VERSION_MAX_ALLOWED < 270000` 时：
  - 将 `HOST_VM_INFO64_COUNT` 重定义为 `0x68`；
  - 用 `KRWHostVMStatistics64Data`（`uint32_t words[0x68]`，共 0x1a0 字节）替换 `vm_statistics64_data_t`；
- 使 iOS 26 SDK 编译出的结构大小/字段数与 iOS 27 运行时 ABI 一致，满足 `krw_ane_read.m` / `krw_bulk.m` 的静态断言。

依据：

- 本机 Xcode 26.3 / iPhoneOS 26.2 SDK 下，SDK 原始 `vm_statistics64_data_t` 为 160 字节、`HOST_VM_INFO64_COUNT` 为 40，而 vendored 源码断言期望 416 字节 / 104，导致编译直接在 `krw_ane_read.m`、`krw_bulk.m` 失败，尚未进入本次下载逻辑。
- 该兼容方式来自个人 Terminus 适配 `739abca` 的 `sources/krw/krw_sdk_compat.h`；官方 Terminus 只针对 iOS 27 SDK，没有这个文件。本分支导入它只为本地旧 SDK 构建。

---

## 4. 验证与依据记录

### 4.1 动态下载逻辑的验证

1. **最小验证 App（KernelcacheProbe）**：整合相同的动态设备/board/候选/Manifest 校验逻辑后在 iPhone 17（`iPhone18,3`，iOS 27.0.1 / build `24A446`）上实际运行；用户反馈开代理/关代理、WiFi/移动数据均能下载，仅直连较慢（性能问题本次不处理）。
2. **在 Mac 上用 Facet 源码做端到端验证**（2026-12-29）：
   - 解析出 board：`V57AP`；
   - 得到 4 个候选（Terminus 原有查找提供的 HTTPS 链接及其 `%2C` 变体、AppleDB 提供的 HTTP 镜像及其 `%2C` 变体）；
   - `BuildManifest` 校验通过：board `V57AP`、build `24A446`、version `27.0.1`；
   - 下载 kernelcache：23,390,449 字节；
   - SHA-256：`594bb83a240f165b2f7494e442287c4957ac60b45034588cbffafbc7b88ae8f`，与个人 Terminus 适配中已有的 `iPhone18,3/24A446` 校验值一致。
3. **Release 构建**：使用 Xcode 26.3 / iPhoneOS 26.2 SDK 执行 `./scripts/build-release.sh` 成功生成 arm64e Release IPA。
4. **设备安装**：已签名安装到用户的 iPhone 17（bundle ID `moe.jabberwocky.facet`，Widget 为 `moe.jabberwocky.facet.Widgets`）；Facet 内部内核控制台的下载流程等待用户手动验证。

### 4.2 依据来源汇总

- 上游问题现象与失败文本：Facet 内核控制台实际报错 `could not download the exact-build kernelcache`。
- 个人 Terminus 适配 `umonaca/Terminus` HEAD `739abca`：
  - `partial.m` 放宽 `Accept-Ranges`；
  - `grabkernel.m/.h` 提供 `grab_kernelcache_from_url`；
  - `krw.m` 提供显式 URL fallback、大小/SHA-256 校验思路；
  - `sources/krw/krw_sdk_compat.h` 提供旧 SDK 兼容。
- 原版 Terminus（`Revealer-team/Terminus`，vendored `ab98ffe`）：不包含个人 fork 的上述适配；官方构建目标为 iOS 27 SDK。
- 上游 Facet（`huami1314/Facet`，`06df506`）：保持其日志文案、错误契约和 `VENDORED.md` 不变。

---

## 5. 明确没有做的事

- 没有在 Facet 中添加任何设备白名单或固定机型/构建 fallback 表；所有候选与 board 均来自运行时设备信息和在线元数据（显式 `hw.target` 优先）。
- 没有改动 KASLR、kernel layout 推导、ANE/socket carrier 选择或 target 推导的核心逻辑。
- 没有处理“直连较慢”的性能优化；按用户要求只保证不同网络环境下可用。
- 没有修改 `Sources/Terminus/VENDORED.md`。
- 没有把分支推送到 `huami1314/Facet` 的 `origin`；本地 `umonaca/Facet` remote 也未配置。

## 6. 给上游 PR 的拆分建议

若之后从本分支拆出给 huami1314 的 PR 分支：

- 应保留：`partial` CDN/Range 加固、`libgrabkernel2` 动态候选与 manifest 校验、`krw.m` 候选尝试/日志接入。
- 应剥离（属于本地 iOS 26 SDK 适配）：`sources/krw/krw_sdk_compat.h`、`krw_internal.h` 对它的 `#import`。上游 CI 使用 Xcode 27 / iOS 27 SDK，不需要该兼容层。
- 本文档也可不进入上游 PR。
