# Kernelcache 下载改动说明（相对上游 huami1314/Facet）

日期：2026-12-29
分支：`fix/kernelcache-download-sdk26`（个人 fork：`umonaca/Facet`，remote `fork`）
当前代码提交：`a6160ce refactor: simplify kernelcache download path`
上游基线：`huami1314/Facet` `main` @ `06df506`

本文说明这个分支相对上游 Facet 改了什么、为什么这样改，以及这些改动的依据和边界。

---

## 1. 上游、个人 fork 和 SDK 边界

需要区分以下项目/范围：

| 项目 | 位置 | 说明 |
| --- | --- | --- |
| 原版 Facet | `huami1314/Facet` | 当前仓库 `origin`，基线 commit `06df506`，**不向其推送** |
| 个人 Facet fork | <https://github.com/umonaca/Facet> | 本次改动的归属 fork，remote `fork`；本分支及 SDK 27 分支推送到此 |
| 原版 Terminus | <https://github.com/Revealer-team/Terminus> | Facet vendored 基线 `ab98ffe`；官方只面向 iOS 27 SDK |
| 个人 Terminus 适配 | <https://github.com/umonaca/Terminus>（本地 HEAD `739abca`） | 改善不同网络/下载环境和手机兼容性的个人适配，不属于官方 Terminus |

关于 SDK：

- 上游 huami1314 的 CI 在 `.github/workflows/build.yml` 使用 `runs-on: xcode-27`，对应 iOS 27 SDK。
- 本机环境是 Xcode 26.3 / iPhoneOS 26.2 SDK。
- `sources/krw/krw_sdk_compat.h` 来自个人 Terminus 适配（`739abca`），**不在官方 Terminus 中**；它只服务于旧 SDK/本地构建兼容。用于上游 PR 的 SDK 27 分支已移除该文件及 `krw_internal.h` 中的 import。
- 按本次要求，`Sources/Terminus/VENDORED.md` 保持与上游 `06df506` 完全一致，未做修改。

精简后的代码 diff（不含本文档和 SDK 26 兼容层 `krw_sdk_compat.h` / `krw_internal.h` import）：9 个文件，`+598 / -170`（净增 428 行）；精简前净增约 614 行，净增行数减少约 30%。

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
- `_getMetadata` 直接发送一次 `Range: bytes=0-0` 的 GET 请求：
  - 要求返回 HTTP 206，避免部分 CDN/代理在 HEAD 上行为不一致的问题（`partial` 本身只依赖分段读取）；
  - 从 `Content-Range` 的 `/total` 解析文件总大小并设为 `_size`，同时验证该 CDN 确实支持 Range；
  - 不再先发 HEAD，也不再有 `Accept-Ranges` 判断和 HEAD/Range 回退分支。

依据：个人 Terminus 适配 `739abca` 已把 `Accept-Ranges` 从强制检查放宽为可选。精简后既然 `partial` 的每次读取都必须是 206，就直接用一次最小 GET Range 完成“是否支持 Range + 文件大小”探测，路径更短、判断更一致。

### 3.2 `libgrabkernel2`：日志 hook 与共享 HTTP 工具

文件：

- `Sources/Terminus/third_party/libgrabkernel2/include/utils.h`
- `Sources/Terminus/third_party/libgrabkernel2/src/utils.m`
- `Sources/Terminus/third_party/partial/include/partial_private.h`

改动：

- 新增 `GrabLogLine(NSString *line)` 和 `GrabSetLogBlock(void (^block)(NSString *line))`；
- 用锁保护全局 block；读取 block 后释放锁再调用，避免重入死锁；
- 去掉末尾换行；没有设置 block 时仍输出到 stdout，保持独立使用时的行为；
- `LOG(fmt, ...)` 改为通过 `GrabLogLine` 输出并带 `libgrabkernel2: ` 前缀；
- `partial_private.h` 的 `log(...)` 改为通过 `GrabLogLine` 输出并带 `partial: ` 前缀，不再只在 DEBUG 编译时才有日志；
- 新增共享同步 GET 助手 `GrabHTTPGetData` / `GrabHTTPGetJSON`（`utils.h/.m`）：ephemeral `NSURLSession`，请求超时 30s、资源超时 90s、同步等待 95s，校验 HTTP 2xx 并可选解析 JSON。原先分散在 `grabkernel.m` 和 `appledb.m` 的两套网络请求合并到这里。

依据：原先 release 构建下载失败时，`partial`/`libgrabkernel2` 内部信息不会进入 Facet 的 `Terminus.log`，无法定位 CDN 差异或具体候选失败阶段。现在 `krw.m` 在下载期间把日志接到 `[self emit:]`，测试日志可完整显示候选、manifest 和下载结果。

### 3.3 `libgrabkernel2`：动态候选发现与精确 build 校验

文件：

- `Sources/Terminus/third_party/libgrabkernel2/include/appledb.h`
- `Sources/Terminus/third_party/libgrabkernel2/src/appledb.m`
- `Sources/Terminus/third_party/libgrabkernel2/include/grabkernel.h`
- `Sources/Terminus/third_party/libgrabkernel2/src/grabkernel.m`

接口：

- `getFirmwareLinksFor(osStr, build, machine)`：AppleDB 查询现在返回该设备/该 build 的**全部**可用链接（元素为 `url` + `isOTA`），而不再只返回首个 URL。`getFirmwareURLFor(...)` 保留为取首项并记录日志的兼容封装。
  - AppleDB 直接 JSON（`https://api.appledb.dev/ios/<os>;<build>.json`）失败或没有匹配时，回退到 all-versions（`main.json.xz`）；
  - 只取 `ipsw` / `ota` 类型，跳过带 `prerequisiteBuild` 的 OTA；
  - `deviceMap` 必须包含当前 machine；
  - 只取 `active` 且非 Apple 开发者认证域名的链接；
  - 有 IPSW 链接时优先 IPSW，没有时才使用 OTA 链接。
- `grab_kernelcache_firmware_candidates(osStr, build, machine)`：不再接受 `manualIPSWURL` 参数，Facet 也没有使用过手动 URL；返回该设备/该 build 的所有候选固件。
- `grab_kernelcache_inspect_ipsw(firmwareURL, isOTA, machine, build, knownBoard, errorMessage)`：下载前读取并校验 `BuildManifest.plist`，返回解析出的 board/build/product version。
- 移除 `grab_kernelcache_from_url`：它原先只是 non-OTA 的快捷封装，现在统一使用 `download_kernelcache_for(boardconfig, zipURL, isOTA, outPath)`（`isOTA` 决定 `BuildManifest.plist` 和资产路径前缀）。
- `grab_kernelcache_board_for_machine` 不再公开；改为 `grabkernel.m` 内部静态函数 `GrabBoardForMachine(machine)`，只在 manifest 存在多个 DeviceClass 且没有 `knownBoard` 时按需调用。

候选收集顺序（全部基于运行时 machine/build，不写死设备表）：

1. AppleDB（一次查询）：`getFirmwareLinksFor` 返回的链接全部加入候选，来源标记 `appledb`；
2. ipsw.me：`https://api.ipsw.me/v4/device/<machine>?type=ipsw`，匹配 `buildid == build`，来源标记 `ipsw.me`；
3. 每个 URL 额外生成逗号与 `%2C` 两种路径变体，并按出现顺序去重。

`BuildManifest.plist` 校验（`GrabResolveManifest`）：

- `GrabReadManifest` 统一负责读取和解析 `BuildManifest.plist`（OTA 为 `AssetData/boot/BuildManifest.plist`，IPSW 为 `BuildManifest.plist`）；
- `GrabCustomerIdentities` 统一过滤 `BuildIdentities`：要求是合法字典、`Info` 为字典、`Variant` 不以 `Research` 开头、`DeviceClass` 非空；`downloadImages` 与 manifest 校验共用这两个函数；
- 若存在 `ProductBuildVersion`，必须严格等于当前运行 build；
- 若存在 `SupportedProductTypes`，必须包含当前 machine；
- 从过滤后的客户 `BuildIdentities.Info.DeviceClass` 收集候选 board：
  - `knownBoard`（`hw.target` 或之前候选 manifest 解析出的 board）存在且匹配时使用它；
  - 否则仅当候选唯一时使用该值；
  - 否则若 `knownBoard` 为空，才按需通过 `GrabBoardForMachine(machine)` 查元数据（AppleDB device JSON 的 `board`，失败再查 ipsw.me 的 `boardconfig`），匹配到则使用；
  - 仍无法匹配时拒绝该候选，避免下错其他设备的 kernelcache。

下载与校验：

- OTA 与 non-OTA 都统一调用 `download_kernelcache_for(resolvedBoard, firmwareURL, isOTA, path)`；
- 文件小于 1 MiB 视为失败并删除；
- 成功后设置不参与 iCloud 备份，并输出字节数；
- 全部候选失败时保持原有日志 `KASLR kernelcache download failed`，上层仍返回原有错误 `could not download the exact-build kernelcache`。

依据：

- 个人 Terminus 适配 `739abca` 在 `krw.m` 中加入了 `KRWKernelcacheDownloadFallback` 表（含 `iPhone18,3/24A446`、`iPhone19,2/24A446` 等固定条目）、大小/SHA-256 校验和显式 URL 回退。
- 本分支不照搬固定设备表，而是按“不写死当前设备型号”的要求，把相同思路推广为：运行时设备信息 + AppleDB/ipsw.me 元数据 + BuildManifest 校验。`partial` 的 CDN 兼容思路和显式 URL 下载接口思路来自个人 Terminus 适配；动态候选、manifest 校验和 `GrabResolveManifest` 是本分支新增泛化。

### 3.4 `krw.m`：候选逐个尝试与日志接入

文件：`Sources/Terminus/sources/krw/krw.m`（并新增 `#import "utils.h"`）

- `downloadKernelcacheToURL:machine:build:` 现在负责安装/清理 `GrabSetLogBlock`，把 `libgrabkernel2` 和 `partial` 的日志送入 `emit:`；
- 实际工作移到 `performKernelcacheDownloadToURL:machine:build:`：
  - 优先使用 `hw.target`；若为空，不再预先查元数据推导 board，只记录 `KASLR hw.target hidden; board will be resolved from BuildManifest`；
  - 生成候选后逐个尝试；
  - 每个候选先调用 `grab_kernelcache_inspect_ipsw`，失败记录拒绝原因，成功记录 manifest 的 build/version/board，并把解析出的 board 作为后续候选的 `knownBoard`；
  - 候选下载统一调用 `download_kernelcache_for(resolvedBoard, firmwareURL, isOTA, url.path)`；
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
- 该兼容方式来自个人 Terminus 适配 `739abca` 的 `sources/krw/krw_sdk_compat.h`；官方 Terminus 只针对 iOS 27 SDK，没有这个文件。本分支导入它只为本地旧 SDK 构建；SDK 27 分支不包含它。

### 3.6 精简内容小结（`a6160ce`）

相对第一版实现，这次精简没有改变下载流程的外部行为，做了以下合并/删减：

- 合并重复网络请求封装为 `GrabHTTPGetData` / `GrabHTTPGetJSON`；
- AppleDB 来源过滤只写一份，`getFirmwareLinksFor` 一次查询供候选使用，`getFirmwareURLFor` 成为取首项的封装，避免 `grabkernel.m` 再次请求 AppleDB；
- 抽出 `GrabReadManifest` / `GrabCustomerIdentities`，`downloadImages` 与 `GrabResolveManifest` 共用；
- board 元数据查询变为 manifest 多 DeviceClass 时的惰性回退，不再每次下载前预查；
- 删除 `manualIPSWURL` 参数、`grab_kernelcache_from_url` 包装、`grab_kernelcache_board_for_machine` 公开接口；
- `partial` 删除 HEAD 元数据路径和 `_probeRangeSupportAndSize` 分叉，统一为直接 GET Range 探测。

---

## 4. 验证与依据记录

### 4.1 动态下载逻辑的验证

1. **最小验证 App（KernelcacheProbe）**：整合相同的动态设备/board/候选/Manifest 校验逻辑后在 iPhone 17（`iPhone18,3`，iOS 27.0.1 / build `24A446`）上实际运行；用户反馈开代理/关代理、WiFi/移动数据均能下载，仅直连较慢（性能问题本次不处理）。
2. **在 Mac 上用 Facet 源码做端到端验证（精简后，2026-12-29）**：
   - `getFirmwareLinksFor` 返回 2 个 AppleDB restore IPSW 链接（HTTPS 与 HTTP 镜像）；
   - 得到 4 个候选（HTTPS 逗号/`%2C` 与 HTTP 逗号/`%2C` 各 2 个，全部来源 `appledb`）；
   - 传入 `knownBoard = nil` 时，`grab_kernelcache_inspect_ipsw` 从 manifest 解析出 board `V57AP`，build `24A446`，version `27.0.1`；
   - 负向校验：错误 build 返回 `not exact build`，错误 machine 返回 `device mismatch`；
   - 下载 kernelcache：23,390,449 字节；
   - SHA-256：`594bb83a240f165b2f7494e442287c4957ac60b45034588cbffaf8bc7b88ae8f`，与个人 Terminus 适配中已有的 `iPhone18,3/24A446` 校验值一致。
3. **Release 构建**：使用 Xcode 26.3 / iPhoneOS 26.2 SDK 执行 `./scripts/build-release.sh` 成功生成 arm64e Release IPA。
4. **设备安装**：精简前的版本已签名安装到用户的 iPhone 17（bundle ID `moe.jabberwocky.facet`，Widget 为 `moe.jabberwocky.facet.Widgets`）；精简后的版本已重新完成 Release 构建及签名，但本次安装时手机未连接（`devicectl` 无法定位设备），待设备连接后重新安装；Facet 内部内核控制台的下载流程等待用户手动验证。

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
- 没有把分支推送到 `huami1314/Facet` 的 `origin`，也没有向上游提交 PR；个人 fork `umonaca/Facet` 配置为 `fork` remote。

## 6. 给上游 PR 的拆分建议

若之后从本分支拆出给 huami1314 的 PR 分支：

- 应保留：`partial` CDN/Range 加固、`libgrabkernel2` 动态候选与 manifest 校验、`krw.m` 候选尝试/日志接入。
- 应剥离（属于本地 iOS 26 SDK 适配）：`sources/krw/krw_sdk_compat.h`、`krw_internal.h` 对它的 `#import`。上游 CI 使用 Xcode 27 / iOS 27 SDK，不需要该兼容层。
- 本文档也可不进入上游 PR。
- SDK 27 分支 `fix/kernelcache-download-sdk27` 已按上述边界独立维护，尚未提交 PR。
