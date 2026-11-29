# 系统信息

一个 iOS 原生 App（Swift + SwiftUI），查看本机系统信息，界面像 iOS 设置那样的分组列表；另有一个“系统配置（MobileGestalt）”页面，可以查看和修改系统底层配置。

> **注意：从 1.1 版起，这个 App 用了私有接口（MobileGestalt），不能再上架 App Store，只能侧载或越狱安装。**
> 主界面的大部分信息只用公开 API；电池健康/循环次数等走 IOKit 私有接口，序列号/UDID/IMEI 走 MobileGestalt，已安装 App 走 LSApplicationWorkspace——这些在普通侧载下拿不到时显示“不可用”，越狱/TrollStore 安装时可用。

## 能看什么

| 分组 | 内容 |
| --- | --- |
| 设备 | 设备名称、型号、机型标识、芯片、发布日期、系统版本、系统版本范围、处理器核心数、CPU 占用、运行时间、序列号、UDID、IMEI、越狱状态、容量版本、设备颜色 |
| 电池 | 电量百分比、充电状态、电池容量、设计容量、循环次数、电池温度、充电功率、电池健康度（后 6 项走 IOKit 私有接口，普通侧载显示“不可用”） |
| 存储 | 总容量、已用、可用、重要用途可用、机会性可用、文件系统类型（无公开 API，显示“不可用”） |
| 内存 | 总内存、可用内存、活跃内存、非活跃内存、联动内存、空闲内存、内存压力（估算） |
| 网络 | 连接类型、IP 地址、IPv6 地址、实时速度、Wi-Fi 名称、DNS 服务器、MAC 地址、运营商、蜂窝信号强度（无公开 API，显示“不可用”） |
| 屏幕 | 尺寸（pt）、分辨率（px）、缩放比例、PPI、亮度、刷新率、HDR、色彩空间 |
| 传感器 | 加速度、陀螺仪、磁力计、气压、相对海拔、环境光（无公开 API，显示“不可用”） |
| CPU | 架构、频率（无公开 API，显示“不可用”）、温度（无公开 API，显示“不可用”） |
| 系统 | 时区、语言、地区、键盘语言、系统启动时间、旁白 VoiceOver、粗体文字、减弱动态效果 |
| 音频 | 当前音量、输出路由、静音状态（无公开 API，显示“不可用”） |
| 蓝牙 | 开关状态、已连接设备数（不扫描无法枚举，显示“不可用”） |
| 已安装 App | 前 20 个（按大小排序，含名字、Bundle ID、大小）；拿不到时整组显示“需要越狱才能查看” |

另外支持：

- **实时刷新**：列表顶部有个“实时刷新”开关（默认开），打开后每 2 秒自动更新 18 个动态信息（CPU 占用、运行时间、电量、充电状态、存储已用/可用、可用内存、活跃内存、空闲内存、连接类型、IP 地址、网络实时速度、亮度、当前音量、加速度、陀螺仪、磁力计、气压）；关掉就只手动下拉刷新。静态信息（型号、芯片、系统版本、存储总量等）只读一次，不重复刷。
- **一键复制/分享**：点右上角的分享按钮，把全部信息拼成一段格式化的中文文本，复制到剪贴板，同时弹出系统分享框。实时刷新开着时，复制的就是最新值。
- **下拉刷新**：列表往下拉，重新读取一次信息。

## 液态玻璃与标签页（1.3 新增）

主界面改成两个标签页：**“信息”**（系统信息主列表，12 组信息 + 实时刷新开关 + 复制/分享按钮）和**“配置”**（MobileGestalt 页面）。原来主列表底部的系统配置入口删掉了，改成第二个标签页。

- **底栏**：iOS 18+ 用新的 `Tab(...)` 写法；iOS 26 上底栏自动是悬浮玻璃胶囊，不用手写悬浮逻辑；iPhone 上往下滚收起、往回滚展开（`.tabBarMinimizeBehavior(.onScrollDown)`）。iOS 16–17 走老式 `.tabItem`，底栏是系统默认样式（不悬浮、不是玻璃）。
- **玻璃**：只用苹果官方接口（`.glassEffect()`、`GlassEffectContainer`、`.buttonStyle(.glass)`）。导航栏的复制/分享按钮是玻璃按钮；“实时刷新”开关区域和原来的系统配置入口（现在是标签页）包了玻璃卡片；信息行本身保持系统默认样式，玻璃只加在控件层，不当内容背景用。
- **低版本回落**：所有玻璃和新 Tab 写法都用 `#available` 包起来。iOS 16–25 显示原来的样子（系统默认材质/毛玻璃、普通底栏），不会空白、不会错位、不会崩。`GlassStyle.swift` 里集中放了版本隔离的 helper（`applyGlassCard()`、`applyGlassButtonStyle()`、`tabBarMinimizeBehaviorIfAvailable()`、`GlassEffectContainerIfAvailable`），调用处只调这一个方法。

## 系统配置（MobileGestalt，1.1 新增）

主界面点“配置”标签页进去。做法参考开源项目 Kianuni/Erosion-CN（只学做法和键列表，用自己的代码实现，没有拷它的文件）。

**能做什么**：

- 列表显示 26 个常用键的当前值，分 5 组：地区、Apple 智能、硬件功能、内部、设备信息（只读）。点一个键进去看详情（键名、类型、实时值、缓存文件值、原厂值），能改值。
- 布尔键用开关改，字符串键用文本框改。改之前弹确认框，写清楚原值和新值；改完重新读取验证，显示成功还是失败，改完请重启手机生效。
- 支持搜索键名或中文名；支持添加自定义键（左滑可删）；自定义键和内置键一样受危险键拦截保护。
- **恢复全部原厂备份**：把系统缓存写回第一次备份时的状态，恢复前交叉核对系统版本、CacheUUID、CacheData 长度、机型，任何一项不一致就拒绝写入。
- **重建系统纯净缓存**：备份损坏、跨版本、跨机型时的最后手段。归档当前备份后删掉系统缓存文件，重启后系统会从硬件重新生成原厂参数。

**键列表**（26 个）：

| 分组 | 键 |
| --- | --- |
| 地区 | 地区代码、系统销售地区、监管型号（可改）；销售地区（只读，iOS 27 写入会触发缓存重置） |
| Apple 智能 | Apple 智能总开关、相册“消除”功能、备忘录手写体合成 |
| 硬件功能 | 灵动岛、全天候显示、全天候显示时间、AOD 鲜艳度、80% 充电上限、开关机提示音、轻点唤醒、相机控制按键、操作按钮、车祸检测、Apple Pencil 支持、PWM 调光、液态玻璃低功耗渲染 |
| 内部 | Apple 内部安装模式、内部版本标识（有风险提示） |
| 设备信息（只读） | 设备类型、机型标识符、设备产品名称、设备市场名称 |

**安全措施**（和 Erosion 同款思路）：

- 第一次修改前自动把原厂文件备份到 App 的 Documents 里（`OriginalGestalt.plist`），附 SHA-256 摘要；关掉一个键时恢复的是备份里的原值，备份里没有就删掉这个键。
- 写前校验（数据够大、是合法 Plist、有非空 CacheExtra 和 CacheData）；原位写回（pwrite 从 0 偏移写、绝不先截断成 0 字节、只在新数据更短时裁尾、F_FULLFSYNC 落盘、读回逐字节校验、失败自动回滚原字节）。
- 危险键黑名单：射频校准（WSKU、天线、基带）、RegionalBehaviorChinaBrick、CacheData 二进制槽位（green-tea / wapi / 混音 / 空间音频等）、CacheData / CacheUUID / CacheVersion 顶层字段，写这些会被拦截。
- 改一个键只改这一个键，不动其他值；恢复时只恢复指定的键。

**风险与限制**（改之前必读）：

- 修改系统底层配置有风险，改错可能导致功能异常甚至无法开机。只改认识的键，改前请记下原值；改完请重启手机验证。
- **写功能需要 App 有文件系统访问权限**（越狱或 TrollStore 安装）。普通侧载时系统缓存文件不可写，页面会如实显示“仅实时查询可用”，写按钮是灰的；实时查询（`MGCopyAnswer`）仍可用。
- **不支持 CacheData 二进制槽位**（green-tea / wapi / 混音 / 空间音频录制等）。那些键不在 CacheExtra 里，Erosion 是靠运行时从 libMobileGestalt.dylib 动态解析槽位偏移再改单个字节，需要按系统版本解析库布局，本 App 不做这部分；写那些键会被黑名单拦截。
- Erosion 能写是因为它自带 worse_query 沙盒逃逸（需要 App Group 权限，且只支持到 iOS 27.3 beta 1）。本 App 不内置这类逃逸，写功能只在 App 本身有文件访问权限时可用。

## 不能看什么（公开 API 的限制）

以下信息没有公开 API 或需要特殊权限，显示“不可用”：

- 文件系统类型、蜂窝信号强度、CPU 频率/温度、静音状态、环境光：没有公开 API
- Wi-Fi 名称：需要 `com.apple.developer.networking.wifi-info` entitlement，没有会显示“不可用”
- MAC 地址：iOS 7 起系统返回占位值 `02:00:00:00:00:00`，显示“不可用”
- 运营商名称：`CTCarrier` 已废弃，多数情况下读不到，显示“不可用”
- 已连接蓝牙设备数：不扫描无法枚举，显示“不可用”

以下信息走了私有接口，普通侧载拿不到、越狱/TrollStore 安装时可用：

- 电池健康、循环次数、电池温度、电池容量、设计容量、充电功率（IOKit `AppleSmartBattery`）
- 已安装 App 列表（LSApplicationWorkspace 或目录枚举），拿不到时整组显示“需要越狱才能查看”

序列号/UDID/IMEI 走 MobileGestalt 实时查询，普通侧载也能用。不在对照表里的机型：型号显示原始机型标识，PPI 显示“不可用”。

任何一项拿不到都会显示“不可用”，不会闪退。

## 隐私

- 不联网，不收集、不上传任何数据
- 没有广告，没有内购

## 怎么编译和安装

需要一台 Mac，装好 Xcode 15 或更新版本。

1. 把 `SystemInfo.zip` 解压，双击 `SystemInfo.xcodeproj`，用 Xcode 打开。
2. 左边选工程 `SystemInfo` → `Signing & Capabilities`，勾上 `Automatically manage signing`，`Team` 选你的 Apple ID（没有付费开发者账号也可以，用个人 Apple ID 就能装到自己的手机上，只是 App 7 天后过期，需要重新安装）。
3. 顶部设备栏选你的 iPhone（手机用数据线连上 Mac，并点“信任此电脑”），或者选一个模拟器。
4. 按 `Cmd + R` 编译运行，App 就装到手机上了。

**安装方式与功能的关系**：普通侧载（个人 Apple ID 签名）能用主界面系统信息 + MobileGestalt 实时查询，但电池深度、已安装 App 列表这些需要越狱的功能会显示“不可用”；MobileGestalt 的**写功能需要 App 有文件系统访问权限**，请用 TrollStore 安装（或越狱环境下带文件访问权限的方式安装）。模拟器上 MobileGestalt 页面只能看到“仅实时查询可用”，写不了。

## 工程结构

```
SystemInfo/
├── SystemInfo.xcodeproj/
│   └── project.pbxproj        # Xcode 工程文件（Bundle ID：com.suzuki.systeminfo）
├── SystemInfo/
│   ├── SystemInfoApp.swift    # @main 入口
│   ├── ContentView.swift      # 主界面：TabView（信息/配置两个标签）+ 液态玻璃
│   ├── DeviceInfo.swift       # 信息收集：六组基础信息 + 运行时间 + 网络实时速度
│   ├── DeviceInfo+DeviceExtras.swift  # 设备扩展（序列号/UDID/IMEI/越狱状态）+ 电池深度（IOKit）+ 系统分组
│   ├── DeviceInfo+MemoryStorage.swift # 内存细分 + 存储细分
│   ├── DeviceInfo+NetworkExtras.swift # 网络扩展（Wi-Fi 名称/IPv6/DNS/MAC/运营商）
│   ├── DeviceInfo+SensorsMedia.swift  # 屏幕扩展 + 传感器/CPU/音频/蓝牙分组
│   ├── DeviceInfo+InstalledApps.swift # 已安装 App 列表（越狱才能查看）
│   ├── GlassStyle.swift       # 液态玻璃样式：applyGlassCard / 玻璃按钮 / 玻璃容器 / 底栏收起，全部包在 #available 里
│   ├── MobileGestalt.swift    # MobileGestalt 读写：MGCopyAnswer 查询、原厂备份、原位安全写、危险键黑名单
│   ├── MobileGestaltView.swift # 系统配置页面：键列表、搜索、详情编辑、自定义键、恢复/重建
│   ├── Info.plist             # 最小配置
│   └── Assets.xcassets/       # App 图标（纯色占位，可自行替换）
└── README.md
```

- 目标：iPhone，iOS 16.0+
- 语言：Swift + SwiftUI
- Bundle ID：`com.suzuki.systeminfo`
- 版本：1.3（1）

## 技术说明

- 机型标识用 `sysctlbyname("hw.machine")`，型号中文名、芯片、发布日期、系统版本范围、PPI 用内置对照表（iPhone 6 到 iPhone 18 全系，共 54 个机型标识、44 款机型；数据来自开源框架 kudit/Device，只取数据）。
- CPU 占用用 `host_processor_info`（`PROCESSOR_CPU_LOAD_INFO`）两次采样算差值，第一次采样只存基线；做法参考 tobecrazy/Arithmetic 的实时刷新思路，但它的 CPU 占用返回的是随机假数据，这里是真的采样值。
- 实时刷新用 `Task.sleep` 做的 2 秒循环，只刷动态值（现在共 18 个，见实时刷新一节），静态值不动；开关关掉时循环跳过刷新。动态值标签名在 `collectDynamic` 与各分组构建处严格一致，定时刷新按组名 + 标签名合并。
- 连接类型用一个持久的 `NWPathMonitor`（只建一次），首次调用最多等 2 秒，之后读缓存；定时刷新直接读缓存，不等待。
- 1.3 新增：液态玻璃只用苹果官方接口（`.glassEffect()`、`.glassEffect(.regular, in: .rect(cornerRadius: 16))`、`GlassEffectContainer`、`.buttonStyle(.glass)`），全部包在 `if #available(iOS 26, *)` 里，低版本原样回落；标签页 iOS 18+ 用新 `Tab(...)` 写法（才能拿到 iOS 26 悬浮玻璃底栏），iOS 16–17 走老式 `.tabItem`；底栏收起 `.tabBarMinimizeBehavior(.onScrollDown)` 只在 iOS 26+ 生效。
- 1.2 新增：运行时间用 `ProcessInfo.processInfo.systemUptime`；网络实时速度用 `getifaddrs` 的 `if_data` 字节计数两次采样算差值；内存细分用 `host_statistics` 的 `vm_statistics`；存储细分用 `volumeAvailableCapacityForImportantUsageKey` / `volumeAvailableCapacityForOpportunisticUsageKey`；Wi-Fi 名称用 `CNCopyCurrentNetworkInfo`（需 wifi-info entitlement）；DNS 用 libresolv `res_ninit`；传感器用 CoreMotion 单例缓存（5 秒无人读自动停，省电）；CPU 架构用 `sysctlbyname("hw.cputype"/"hw.cpusubtype")`；音量与输出路由用 `AVAudioSession`；蓝牙开关先读 `CBCentralManager.authorization`（不弹窗），只有已授权才初始化管理器读状态；已安装 App 先试 LSApplicationWorkspace（dlopen 私有框架），再试目录枚举，拿不到整组显示“需要越狱才能查看”。
- MobileGestalt 读：`MGCopyAnswer` 从 `/usr/lib/libMobileGestalt.dylib` 动态解析（dlopen + dlsym，只读，遵循 +1 Copy 规则），普通侧载也能用；另直接读系统缓存 plist 文件（能读到才显示文件值）。写：整份 plist 读进内存改 CacheExtra → 写前校验 → 原位写回（pwrite、F_FULLFSYNC、读回校验、失败自动回滚）；首次写前自动备份原厂文件 + SHA-256。危险键黑名单、恢复交叉核对、重建纯净缓存的做法参考 Erosion-CN，只学做法和键列表，用自己的代码实现。CacheData 二进制槽位不支持；本 App 不内置 worse_query 沙盒逃逸。
