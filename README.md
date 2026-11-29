# 系统信息

一个 iOS 原生 App（Swift + SwiftUI），查看本机系统信息：电源/温度/充电器三个仪器面板标签 + 设备分组列表 + 充电历史。

> **注意：这个 App 用了私有接口，不能上架 App Store，只能侧载或越狱安装。**
> 主界面的大部分信息只用公开 API；电池健康/循环次数等走 IOKit 私有接口，序列号/UDID/IMEI 走 MobileGestalt 实时查询，已安装 App 走 LSApplicationWorkspace——这些在普通侧载下拿不到时显示“未获得数据”，越狱/TrollStore 安装时可用。

## 界面：5 个标签（MiniWatts 布局）

主界面是底栏 5 个标签（iOS 26+ 编译后底栏是悬浮玻璃胶囊外观，iOS 16–25 是传统底部通栏）：

| 标签 | 内容 |
| --- | --- |
| 电源 | 就是原来的电池详情页，9 段全在里面，不再另设详情页入口：顶部大字电量 + 环形圈 + 状态胶囊（含 HID 输入功率），中间电量条 + 电压/电流/温度、功率流向图（充电器输入功率是 HID 实测，不再是 —，有真分流条和效率）、充满预测、容量对照、温度状态、本次充电、近 3 分钟曲线、电池细节。实时刷新开关在这一页顶部。 |
| 温度 | 系统热状态（公开 API）+ 电池温度（TG0B/TG0C/TG0H/TG0V 4 个键各自的值 + 中位数）+ CPU 温度（无公开 API，显示“不可用”）+ HID 温度传感器列表（按名排，不画位置示意图）。 |
| 充电器 | HID 读到的充电器信息：功率对照（输入功率 / 额定功率 + 利用率）、握手信息（名称/制造商/型号/序列号/来源/功率档/协商上限/传输方式）、PD 档位（UsbHvcMenu，当前协商中的高亮）、实时轨（USB-C 输入/无线输入/电池轨的电压 × 电流 + 功率）、线缆与连接（线缆电阻/电压降/路径损耗/电流占比，单次采样，仅供参考）。未插充电器时只显示“未连接”+ 实时轨。 |
| 设备 | 原来 12 组里的 11 组（设备、存储、内存、网络、屏幕、传感器、CPU、系统、音频、蓝牙、已安装 App），分组和顺序与原来一模一样；电池组不在这里，在电源标签。 |
| 历史 | 本次 App 运行内的充电历史，没有持久化，关 App 清零：进行中的本次充电（充入电量/充入 mAh/峰值功率/充电器）、全部会话合计、已结束的会话列表（充电器名、时间·时长、电量区间、峰值）、功率曲线（近 3 分钟，电源标签同款采样）。 |

## 能看什么

| 分组 | 内容 |
| --- | --- |
| 设备 | 设备名称、型号、机型标识、芯片、发布日期、系统版本、系统版本范围、处理器核心数、CPU 占用、运行时间、序列号、UDID、IMEI、越狱状态、容量版本、设备颜色 |
| 电池 | 电量百分比、充电状态、电池容量、设计容量、循环次数、电池温度、充电功率、电池健康度、电池电压、电池电流、充电器输入功率、充电器输入电压、充电器输入电流（后 9 项走 IOKit/HID 私有接口，普通侧载显示“未获得数据”；电池温度优先用 HID 的 4 个传感器取中位数，读不全退回注册表单点）。电池的全部详情在“电源”标签。 |
| 存储 | 总容量、已用、可用、重要用途可用、机会性可用、文件系统类型（无公开 API，显示“不可用”） |
| 内存 | 总内存、可用内存、活跃内存、非活跃内存、联动内存、空闲内存、内存压力（估算） |
| 网络 | 连接类型、IP 地址、IPv6 地址、实时速度、Wi-Fi 名称、DNS 服务器、MAC 地址、运营商、蜂窝信号强度（无公开 API，显示“不可用”） |
| 屏幕 | 尺寸（pt）、分辨率（px）、缩放比例、PPI、亮度、刷新率、HDR、色彩空间 |
| 传感器 | 加速度、陀螺仪、磁力计、气压、相对海拔、环境光（无公开 API，显示“不可用”） |
| CPU | 架构、频率（无公开 API，显示“不可用”）、温度（无公开 API，显示“不可用”） |
| 系统 | 时区、语言、地区、键盘语言、系统启动时间、旁白 VoiceOver、粗体文字、减弱动态效果 |
| 音频 | 当前音量、输出路由、静音状态（无公开 API，显示“不可用”） |
| 蓝牙 | 开关状态、已连接设备数（不扫描无法枚举，显示“未获得数据”） |
| 已安装 App | 前 20 个（按大小排序，含名字、Bundle ID、大小）；拿不到时整组显示“需要越狱才能查看” |

另外支持：

- **实时刷新**：电源标签顶部有个“实时刷新”开关（默认开），打开后每 2 秒自动更新 34 个动态信息——基础 10 个（CPU 占用、运行时间、电量、充电状态、存储已用、存储可用、可用内存、连接类型、IP 地址、网络实时速度）、电池 11 个（电池容量、设计容量、循环次数、电池温度、充电/放电功率、电池健康度、电池电压、电池电流、充电器输入功率、充电器输入电压、充电器输入电流）、内存 5 个（活跃内存、非活跃内存、联动内存、空闲内存、内存压力）、传感器/媒体 8 个（亮度、当前音量、加速度、陀螺仪、磁力计、气压、相对海拔、蓝牙开关状态）；关掉就只手动下拉刷新。静态信息（型号、芯片、系统版本、存储总量等）只读一次，不重复刷。
- **一键复制/分享**：点右上角的分享按钮，把全部信息拼成一段格式化的中文文本，复制到剪贴板，同时弹出系统分享框。实时刷新开着时，复制的就是最新值。
- **下拉刷新**：列表往下拉，重新读取一次信息。

## 液态玻璃（1.3 新增）

主界面是 5 标签（电源/温度/充电器/设备/历史），每个标签右上角都有复制/分享按钮。

- **玻璃**：只用苹果官方接口（`.glassEffect()`、`GlassEffectContainer`、`.buttonStyle(.glass)`）。导航栏的复制/分享按钮是玻璃按钮；“实时刷新”开关区域包了玻璃卡片；信息行本身保持系统默认样式，玻璃只加在控件层，不当内容背景用。电源/温度/充电器/历史四个标签的面板背景是 MiniWatts 式的仪器面板（渐变 + 网格 + 顶部光晕，见下）。
- **低版本回落**：所有玻璃都用 `#available` 包起来。iOS 16–25 显示原来的样子（系统默认材质/毛玻璃），不会空白、不会错位、不会崩。`GlassStyle.swift` 里集中放了版本隔离的 helper（`applyGlassCard()`、`applyGlassButtonStyle()`、`GlassEffectContainerIfAvailable`），调用处只调这一个方法。

## 不能看什么（公开 API 的限制）

以下信息没有公开 API 或需要特殊权限，显示“不可用”：

- 文件系统类型、蜂窝信号强度、CPU 频率/温度、静音状态、环境光：没有公开 API
- Wi-Fi 名称：需要 `com.apple.developer.networking.wifi-info` entitlement，没有该 entitlement 时显示“没有权限”；Wi-Fi 没开或没连上时显示“未获得数据”
- MAC 地址：iOS 7 起系统返回占位值 `02:00:00:00:00:00`，读到占位值显示“没有权限”；读不到显示“未获得数据”
- 运营商名称：`CTCarrier` 已废弃，多数情况下读不到，显示“未获得数据”
- 已连接蓝牙设备数：不扫描无法枚举，显示“未获得数据”

以下信息走了私有接口，普通侧载拿不到、越狱/TrollStore 安装时可用：

- 电池健康、循环次数、电池温度、电池容量、设计容量、充电功率（IOKit `AppleSmartBattery`）
- 已安装 App 列表（LSApplicationWorkspace 或目录枚举），拿不到时整组显示“需要越狱才能查看”

序列号/UDID/IMEI 走 MobileGestalt 实时查询，普通侧载也能用。不在对照表里的机型：型号显示原始机型标识，PPI 显示“不可用”。

拿不到的项不会闪退，按没有权限 / 未获得数据 / 不可用三档显示。

## 隐私

- 不联网，不收集、不上传任何数据
- 没有广告，没有内购

## 怎么编译和安装

需要一台 Mac，装好 Xcode 15 或更新版本。

1. 把 `SystemInfo.zip` 解压，双击 `SystemInfo.xcodeproj`，用 Xcode 打开。
2. 左边选工程 `SystemInfo` → `Signing & Capabilities`，勾上 `Automatically manage signing`，`Team` 选你的 Apple ID（没有付费开发者账号也可以，用个人 Apple ID 就能装到自己的手机上，只是 App 7 天后过期，需要重新安装）。
3. 顶部设备栏选你的 iPhone（手机用数据线连上 Mac，并点“信任此电脑”），或者选一个模拟器。
4. 按 `Cmd + R` 编译运行，App 就装到手机上了。

**安装方式与功能的关系**：普通侧载（个人 Apple ID 签名）能用主界面系统信息，但电池深度、已安装 App 列表这些需要越狱的功能会显示“未获得数据”；请用 TrollStore 安装（或越狱环境下带文件访问权限的方式安装）才能看到全部信息。

## 工程结构

```
SystemInfo/
├── SystemInfo.xcodeproj/
│   └── project.pbxproj        # Xcode 工程文件（Bundle ID：com.suzuki.systeminfo）
├── SystemInfo/
│   ├── SystemInfoApp.swift    # @main 入口
│   ├── ContentView.swift      # 主界面：5 标签 TabView + 设备标签列表 + 共用分享按钮
│   ├── TabViews.swift         # 温度/充电器/历史三个标签 + 各自的 ViewModel
│   ├── DeviceInfo.swift       # 信息收集：六组基础信息 + 运行时间 + 网络实时速度
│   ├── DeviceInfo+DeviceExtras.swift  # 设备扩展（序列号/UDID/IMEI/越狱状态）+ 电池深度（IOKit）+ 系统分组
│   ├── DeviceInfo+HID.swift   # HID PMU 传感器：充电器输入功率（VQ0u × IQ0u）+ 充电器信息（PD 握手）+ 电池温度中位数（TG0B/TG0C/TG0H/TG0V），2 秒缓存快照
│   ├── DeviceInfo+MemoryStorage.swift # 内存细分 + 存储细分
│   ├── DeviceInfo+NetworkExtras.swift # 网络扩展（Wi-Fi 名称/IPv6/DNS/MAC/运营商）
│   ├── DeviceInfo+SensorsMedia.swift  # 屏幕扩展 + 传感器/CPU/音频/蓝牙分组
│   ├── DeviceInfo+InstalledApps.swift # 已安装 App 列表（越狱才能查看）
│   ├── GlassStyle.swift       # 液态玻璃样式：applyGlassCard / 玻璃按钮 / 玻璃容器，全部包在 #available 里
│   ├── BatteryDetailView.swift # 电源标签：大字电量 + 容量对照条 + 功率流向图 + 电池细节（数据复用 collectBatteryDynamic 的电池项 + HID 快照）；MW* 组件与解析/格式化函数供另三个标签复用
│   ├── Info.plist             # 最小配置
│   └── Assets.xcassets/       # App 图标（发光圆环图标）
└── README.md
```

- 目标：iPhone，iOS 16.0+
- 语言：Swift + SwiftUI
- Bundle ID：`com.suzuki.systeminfo`
- 版本：1.7

## 技术说明

- 机型标识用 `sysctlbyname("hw.machine")`，型号中文名、芯片、发布日期、系统版本范围、PPI 用内置对照表（iPhone 6 到 iPhone 18 全系，共 54 个机型标识、44 款机型；数据来自开源框架 kudit/Device，只取数据）。
- CPU 占用用 `host_processor_info`（`PROCESSOR_CPU_LOAD_INFO`）两次采样算差值，第一次采样只存基线；做法参考 tobecrazy/Arithmetic 的实时刷新思路，但它的 CPU 占用返回的是随机假数据，这里是真的采样值。
- 实时刷新用 `Task.sleep` 做的 2 秒循环，只刷动态值（现在共 34 个，见实时刷新一节），静态值不动；开关关掉时循环跳过刷新。动态值标签名在 `collectDynamic` 与各分组构建处严格一致，定时刷新按组名 + 标签名合并。
- HID 充电器输入功率用 `IOHIDEventSystemClient` 读 PMU 传感器：`VQ0u`（USB-C 输入电压）× `IQ0u`（USB-C 输入电流）；无线充电没有输入电流传感器（只有 `VQ1u` 电压），输入功率显示“—”；电池温度取 `TG0B/TG0C/TG0H/TG0V` 4 个中位数，读不全退回注册表单点；充电器信息走 powerd 的 `IOPSCopyExternalPowerAdapterDetails`（PD 握手、档位、协商上限），拿不到时用 `AppleSmartBattery` 注册表里的 `AdapterDetails` 补。同一进程只建一个 HID 客户端（再建一个全读 NaN），全 App 共用一个实例 + 2 秒缓存快照；iOS 27 同键双份服务取平均；温度只认 -40…150 °C，`tcal` 是校准常数不参与排名；入电池功率比输入读数大得离谱时输入记为“可能不完整”，不参与派生计算。iPhone 18 Pro Max 在 >30W 时输入只读到一半（第二路传感器不覆盖），代码里留了注释，UI 上不特殊处理、不修正数字；17 Pro Max 上未验证。
- 电源/温度/充电器/历史四个标签的布局参考开源项目 MiniWatts（Apache 2.0，`gregsramblings/MiniWatts`，见 `MINIWATTS_UI_RESEARCH.md`）：Panel 卡片（18pt 圆角/16pt 内边距/14pt 间距）、PowerRing、Metric、Pill、BarRow、DetailRow、配色与字体数值；按中文文案和 iOS 16 兼容性重写，没有整文件复制。MiniWatts 的 5 标签结构照搬，数据层按我们的换：放电功率用注册表 `InstantAmperage` 实测（MiniWatts 是百分比估算，我们的更准，不改）；热力图不画（没有位置数据）；配件页不学（MiniWatts 自己承认那页功能是死的）。
- 连接类型用一个持久的 `NWPathMonitor`（只建一次），首次调用最多等 2 秒，之后读缓存；定时刷新直接读缓存，不等待。
- 1.3 新增：液态玻璃只用苹果官方接口（`.glassEffect()`、`.glassEffect(.regular, in: .rect(cornerRadius: 16))`、`GlassEffectContainer`、`.buttonStyle(.glass)`），全部包在 `if #available(iOS 26, *)` 里，低版本原样回落。
- 1.2 新增：运行时间用 `ProcessInfo.processInfo.systemUptime`；网络实时速度用 `getifaddrs` 的 `if_data` 字节计数两次采样算差值；内存细分用 `host_statistics` 的 `vm_statistics`；存储细分用 `volumeAvailableCapacityForImportantUsageKey` / `volumeAvailableCapacityForOpportunisticUsageKey`；Wi-Fi 名称用 `CNCopyCurrentNetworkInfo`（需 wifi-info entitlement）；DNS 用 libresolv `res_ninit`；传感器用 CoreMotion 单例缓存（实时刷新开着时持续采集，关掉/进后台 5 秒后停）；CPU 架构用 `sysctlbyname("hw.cputype"/"hw.cpusubtype")`；音量与输出路由用 `AVAudioSession`；蓝牙真的创建 `CBCentralManager` 触发系统权限弹窗（没授权显示“没有权限”），已安装 App 先试 LSApplicationWorkspace（dlopen 私有框架），再试目录枚举，拿不到整组显示“需要越狱才能查看”。
