# 「系统信息」SystemInfo 深度复查报告 v2

- 复查日期：2026-11-29 23:0x
- 复查范围：`~/workspace/SystemInfo/SystemInfo/` 全部 10 个.swift 文件（3,565 行）+ Info.plist + `SystemInfo.xcodeproj/project.pbxproj` + AppIcon + README.md
- 复查方式：三条线并行逐文件通读源码（A 线数据层、B 线界面层 + 电池页、C 线传感器 + 已安装 App + 配置），每条问题均有文件名 + 行号/函数名证据；上一版 26 条逐项核对，不重复报已修的
- 结论：**必现崩溃 0 条；会崩 2 条（均为疑似/潜在）；功能错 14 条；隐患 23 条；共 39 条**。另确认 Erosion 删除干净、mgQueryLiveRaw 补回正确、IOKit 二次释放无复发路径

## 总览

| 分级 | 数量 | 说明 |
|---|---|---|
| 会崩 | 2 | 均为疑似/潜在，无必现崩溃 |
| 功能错 | 14 | 显示错、算错、逻辑错，用户可见 |
| 隐患 | 23 | 竞态、性能、文案、配置、静默失败 |
| 上一版 26 条 | 18 已修、5 作废、3 未真修/只修一半 | 见 §五 |

---

## 一、会崩（2 条，均为疑似/潜在）

### V2-C1. `cpuUsage()` 读 tick 数组没有任何越界检查

- 位置：`DeviceInfo.swift:261-296`（`cpuUsage()`）
- 证据：
```swift
let perCPU = MemoryLayout<processor_cpu_load_info>.size / MemoryLayout<integer_t>.size
for i in 0..<Int(cpuCount) {
let base = i * perCPU
let userTicks = ticks(info[base + Int(CPU_STATE_USER)]) // 下标最大 base+3
```
没有任何 `base + 3 < Int(cpuInfoCount)` 的检查。`host_processor_info` 返回的 `cpuInfoCount`（单位是 `integer_t` 个数）是唯一能证明数组有多长的数，代码拿到了却只用来算 `vm_deallocate` 的大小，没用来验下标。
- 为什么是问题：今天 `perCPU` 算出来是 4、`CPU_STATE_MAX` 也是 4，所以刚好不出界；但这个等式没有任何编译期/运行期保证，SDK 或内核改一下 `processor_cpu_load_info` 定义就越界读堆外内存。
- 影响：读越界轻则 CPU 占用算出野值，重则崩溃。
- 修法建议：循环前 `guard cpuInfoCount >= cpuCount * perCPU`，不满足直接返回 `nil`；或把 `info` 当 `[integer_t]` 切片、按 `cpuInfoCount` 限长。

### V2-C2. tick 计数按有符号 `integer_t` 读，累计超 2³¹ 后变负被截成 0

- 位置：`DeviceInfo.swift:261-296`、`ticks()`（约 300 行）
- 证据：
```swift
private static func ticks(_ value: integer_t) -> UInt64 {
return value > 0? UInt64(value): 0
}
```
`processor_cpu_load_info` 的 `cpu_ticks` 在头文件里是 `unsigned int[CPU_STATE_MAX]`，代码经 `processor_info_array_t`（`integer_t*`）读出来，超过 `Int32.max` 的 tick 会变成负数，再被 `ticks()` 当成 0。
- 为什么不确定：tick 增长速度取决于内核调度 tick 频率，粗估要连续开机数月才到 2³¹，手头没有长开机真机可验证；且每次重启 tick 清零。所以写“疑似”，不是定论。
- 影响：若触发，某核的 user/system/idle 全部归零，`totalDelta` 失真，CPU 占用率跳变或长期偏低。
- 修法建议：把 `info` 按 `UInt32`/`natural_t` 解读，或 `ticks()` 入参改 `UInt32`。

---

## 二、功能错（14 条）

### V2-F1. 实时网速把同一接口算了 2–3 遍，下行/上行虚高 2–3 倍

- 位置：`DeviceInfo.swift:524-550`（`networkBytes()`）
- 证据：
```swift
while let current = ptr {
let interface = current.pointee
let name = String(cString: interface.ifa_name)
// 跳过回环接口 lo0
if name!= "lo0", let data = interface.ifa_data {
let ifData = data.assumingMemoryBound(to: if_data.self).pointee
rx += UInt64(ifData.ifi_ibytes)
tx += UInt64(ifData.ifi_obytes)
}
ptr = interface.ifa_next
}
```
- 为什么是问题：`getifaddrs` 是按（接口 × 地址族）返回链表的，`en0` 会出现 IPv4、IPv6、`AF_LINK` 三条记录，三条的 `ifa_data` 指向**同一个** `if_data`。按接口名去重前直接累加，`en0` 的字节就被加了 3 次；`pdp_ip0`、`utun` 同理。上一版 F4 只修了“跳过 lo0”，没修“同一接口多地址重复计数”。
- 影响：网速显示是真实值的约 2–3 倍；VPN 接入/断开、IPv6 地址增减时重复倍数会变，速度还会无故跳变一次。
- 修法建议：用一个 `Set<String>` 记已算过的接口名，同一 `name` 只加一次 `ifa_data`。

### V2-F2. 电压/电流进了动态刷新、却没有对应的静态项，主列表里永远不显示；分享文本里也没有

- 位置：`DeviceInfo+DeviceExtras.swift:37-43`（`extraBatteryItems()`，6 项）、`:301-335`（`extraBatteryDynamicValues()`，8 项）；`ContentView.swift:163-186`（`refreshDynamic()`）；`ContentView.swift:149-151`（`shareText`）
- 证据：静态只有 6 项——电池容量、设计容量、循环次数、电池温度、充电/放电功率、电池健康度，**没有“电池电压”“电池电流”**；动态却有 8 项，多了：
```swift
DynamicValue(section: "电池", label: "电池电压", value: voltageText),
DynamicValue(section: "电池", label: "电池电流", value: currentText)
```
主列表 `refreshDynamic()` 按组名+标签找行，找不到就跳过，只有充/放电功率有旧标签替换分支，电压/电流没有——所以每 2 秒算出来的电压/电流在主列表直接被丢弃。`formattedText` 只拼 `sections`，分享文本里也没有电压电流。
- 为什么是问题：要么这两项就该出现在主列表（那静态项漏了），要么就不该进 `collectDynamic()`（那白算）。现在是两边各做一半。详情页能读到（直接读 `collectDynamic()` 按 label 存字典），恰好证明数据层算出来了、是主列表的静态项漏了。
- 影响：用户在主列表看不到电压/电流；详情页看到电压电流、点分享发出去的文本里没有，不一致。
- 修法建议（二选一，需 Suzuki 定）：A. `extraBatteryItems()` 末尾补“电池电压”“电池电流”两项（与动态 label 一字不差，注释“6 项”同步改成 8 项）；B. 明确电压/电流只给详情页，不进主列表动态，`collectDynamic()` 里拆一个只供详情页用的电池专用入口。选 A 时分享文本自然就有了。

### V2-F3. IOKit 一次读不到，正在放电也会被标成“充电功率 / 未获得数据”

- 位置：`DeviceInfo+DeviceExtras.swift:275-289`（`dx1PowerItem(props:)`）
- 证据：
```swift
guard let amperage = props.flatMap({ dx1BatteryInt($0, "InstantAmperage")}),
let voltage = props.flatMap({ dx1BatteryInt($0, "Voltage")}) else {
return ("充电功率", "未获得数据") // ← 不管当时是不是在放电，默认都是“充电功率”
}
```
- 为什么是问题：`props == nil` 只说明“这次没读到”，不是“在充电”。函数手头明明有 `UIDevice.current.batteryState`（下面几行就用它分充电/放电），兜底分支却没用它。上一版 H15 只修了“电流取绝对值防负瓦数”，没修这个默认标签。
- 影响：放电中某次 IOKit 读失败（或刚启动第一次），主列表的“放电功率”行会被 `refreshDynamic()` 的旧标签替换逻辑整行换成“充电功率 / 未获得数据”；下次读成功又换回去——标签来回闪。详情页也一样：`values["放电功率"]` 被删，`powerLabel` 回落到“充电功率”，功率流向判断跟着错一次。
- 修法建议：兜底时按 `batteryState` 给标签（充电中/已充满→“充电功率”，其余→“放电功率”），值仍是“未获得数据”；更好的是读不到时**不返回这一项**（跳过本次更新），而不是发一个错误标签的“未获得数据”。

### V2-F4. “IPv6 地址”取到的通常是链路本地地址 `fe80::`，不是可路由的全局地址

- 位置：`DeviceInfo+NetworkExtras.swift:54-89`（`dx3IPv6Address()`）；同款问题在 `DeviceInfo.swift:466-516`（`ipAddress()` 的 IPv6 回落分支）
- 证据：循环第一个命中的 IPv6 就返回，没有任何过滤。`en0` 上几乎永远先有一个 `fe80::` 链路本地地址，它排在全局地址前面。
- 为什么是问题：用户要的是能上网的 IPv6，`fe80::xxxx` 没有 scope id、出了本链路不可用，显示它等于显示了一个不能用的地址。IPv4 那边上一版 F4 修了“优先 en0”，IPv6 这边没修对等的“优先全局”。
- 影响：Wi-Fi 下 IPv6 行大概率显示 `fe80::…`，用户会以为 IPv6 不通或地址错了。
- 修法建议：跳过 `fe80::/10`（链路本地）、`::1`、`fd00::/8`（ULA 可酌情后排），优先取 `en0` 的全局单播；都没有再回落到第一个；仍没有才是“未获得数据”。

### V2-F5. Wi-Fi 没开 / 没连上时，“Wi-Fi 名称”也显示“没有权限”

- 位置：`DeviceInfo+NetworkExtras.swift:41-52`（`dx3WiFiSSID()`）
- 证据：
```swift
guard let info = CNCopyCurrentNetworkInfo("en0" as CFString) as? [String: Any],
let ssid = info[kCNNetworkInfoKeySSID as String] as? String,
!ssid.isEmpty else {
return "没有权限"
}
```
- 为什么是问题：`CNCopyCurrentNetworkInfo` 返回 nil 有三种完全不同的原因——缺 `wifi-info` entitlement（真没权限）、Wi-Fi 开关关了、没连任何网络。代码把三种都写成“没有权限”，按三档规则，后两种应是“未获得数据”。函数内部无法区分 entitlement 缺失和未连接，但“一律写没有权限”就是错的那个选择。
- 影响：用户关掉 Wi-Fi 会看到“没有权限”，会误以为要去设置里授权（而这个 entitlement 弹窗根本给不了）。
- 修法建议：`CNCopyCurrentNetworkInfo` 为 nil 时先看系统 Wi-Fi 状态（`NWPathMonitor` 已有现成的 `cachedTypeNow()`），未连接写“未获得数据”；只有确认缺 entitlement 才写“没有权限”。若实在无法区分，宁可写“未获得数据”也不要写“没有权限”。

### V2-F6. `collectDynamic()` 注释写“共 29 个”，实际是 31 个

- 位置：`DeviceInfo.swift:98-99`
- 证据：注释 `只收集动态值（定时刷新用，不碰静态值），共 29 个`；实际 `10（基础） + 8（电池，含新加电压/电流） + 5（内存） + 8（传感器/媒体） = 31`。电压/电流是这次新加的 2 项，注释没跟着改。
- 为什么是问题：动态项数是刷新逻辑的契约，数错了以后再加项更容易漏核对（V2-F2 就是同类漏核对）。
- 影响：只影响读代码的人核对项数。
- 修法建议：注释改成 31；或更好——把“共 N 个”改成不写死数字，或加一个断言数 `collectDynamic().count`。

### V2-F7. “容量版本”没有离标准值多远的校验，超出范围的机型也会被硬归到某一档

- 位置：`DeviceInfo+DeviceExtras.swift:202-216`（`dx1CapacityVersionText()`）
- 证据：
```swift
let standards: [Double] = [64, 128, 256, 512, 1024, 2048]
guard let nearest = standards.min(by: { abs($0 - totalGB) < abs($1 - totalGB)}) else {
return "未获得数据"
}
return "\(Int(nearest)) GB"
```
只取最近档，不判断最近档离得多远：总量 30 GB 会显示“64 GB”，总量 3000 GB 会显示“2048 GB”，总量落在两档正中间（如 192 GB）也会硬判一档。
- 为什么是问题：`volumeTotalCapacityKey` 读到的是文件系统总量，不是标称容量，本身就有系统分区开销；没有容差门控，标称值以外的任何总量都会被“四舍五入”成一个看起来很确定的错误答案，比显示“未获得数据”更误导。
- 影响：小众容量/未来机型（如 4096 GB）必错；现有 64–2048 GB 机型在总量接近两档中点时也可能错档。
- 修法建议：最近档的相对误差超过约 20%（或绝对差超过该档的 1/4）时返回“未获得数据”；同时把上限档放宽到 4096 GB 或按“超过最大档即未获得数据”处理。

### V2-F8. F2 未真修：传感器首屏仍 5 项全“未获得数据”，`dx4PrimeFromLive` 几乎是死代码

- 位置：`DeviceInfo+SensorsMedia.swift:352-367`（`dx4PrimeFromLive`）、`:400-404`（`dx4NoteRead`）
- 证据：`dx4NoteRead` 是先启动、启动完才 prime；prime 只读 `motionManager.accelerometerData` 等“现成值”。且 `collectAll()` 里 `sensorSection()` 是在 CPU 基线 0.2 秒等待 + 设备/电池/存储/内存/网络/屏幕 6 组之后才调的——但传感器更新是在 `sensorSection()` 内第一次读缓存时才启动，前面那 0.2 秒 + 网络等待对传感器毫无帮助。启动后同步读 `accelerometerData` 时首个采样还没到，必为 nil；气压/海拔连 prime 都没有（注释自己承认“CMAltimeter 没有同步取最新值的接口，只能等回调”）。
- 为什么是问题：prime 只在“更新已跑起来、但回调还没写缓存”的窗口有用，而回调 0.5 秒间隔一到就会写缓存，prime 能命中的窗口几乎不存在。首屏行为与修前完全一样：5 项先显示“未获得数据”，2 秒定时器下一跳才出值。唯一真实改进是文案从“不可用”改成了“未获得数据”（分档对了）。
- 影响：首次进 App 传感器分组仍是全空值，用户仍会以为传感器坏了。
- 修法建议：真修需在 `collectAll()` 里先启动传感器、等首个回调（或等 0.5 秒）再拼 `sensorSection()`；或首屏先显示“正在读取…”占位。`dx4PrimeFromLive` 可保留但别再当作 F2 的修法证据。

### V2-F9. `NSBluetoothAlwaysUsageDescription` 文案与实际行为直接矛盾

- 位置：`SystemInfo/Info.plist`，`NSBluetoothAlwaysUsageDescription`
- 证据：plist 文案是“用于显示蓝牙开关状态。仅在系统已授予蓝牙权限时读取，**不会主动请求授权**。”但 `DeviceInfo+SensorsMedia.swift:222-226`：
```swift
// 创建 manager 即触发系统蓝牙权限弹窗（Info.plist 里已有 NSBluetoothAlwaysUsageDescription）。
dx4BluetoothManager.shared.dx4EnsureCreated()
```
且类注释明确写“创建 CBCentralManager 就会触发系统蓝牙权限弹窗……不要只查 authorization 而不创建”。这也与 2026-11-29 21:15 的规则（权限要主动弹申请）一致，plist 文案与规则、代码三方中的两方冲突。
- 为什么是问题：这行文案就是蓝牙弹窗里显示给用户的理由。用户在弹窗里看到“不会主动请求授权”的同时，正被主动请求授权。
- 影响：用户困惑；且文案会误导后人以为蓝牙是“只读已授权状态”，可能把 `dx4EnsureCreated()` 当 bug 删掉，F1 回归。
- 修法建议：改成“用于显示蓝牙开关状态。首次打开时会请求蓝牙权限，授权后才能读取开关状态。”

### V2-F10. README 的“18 个动态信息”已过时，实际是 31 个；两处分档写错

- 位置：`README.md`“实时刷新”一节、“不能看什么”一节
- 证据：
- README 写“每 2 秒自动更新 18 个动态信息（CPU 占用、运行时间、电量、充电状态、存储已用/可用、可用内存、活跃内存、空闲内存、连接类型、IP 地址、网络实时速度、亮度、当前音量、加速度、陀螺仪、磁力计、气压）”；实际是 31 个（基础 10 + 电池 8 + 内存 5 + 传感器/媒体 8）。README 的清单漏了**相对海拔、蓝牙开关状态**和全部电池/内存补充项（F1、F3 修完后新增的动态项都没同步进文档）。
- README 两处写“已连接设备数（不扫描无法枚举，显示‘不可用’）”，但代码 `SensorsMedia.swift:100-102` 返回的是“**未获得数据**”（代码的分档是对的：扫描本可以拿到，只是不扫；README 错）。
- README 写“Wi-Fi 名称：需要 wifi-info entitlement，没有会显示‘不可用’”，但代码返回“没有权限”（见 V2-F5）。
- README“不能看什么”末尾写“任何一项拿不到都会显示‘不可用’，不会闪退”——与三档规则直接冲突，大部分拿不到的项现在显示“未获得数据”。
- 另：README 工程结构里“App 图标（纯色占位，可自行替换）”一句已过时（现在是发光圆环图标）。
- 影响：文档与 App 行为对不上，Suzuki 按 README 核对时会误判为 bug；或后人按 README 把代码分档改回去。
- 修法建议：实时刷新改成 31 个并补全清单；已连接设备数、Wi-Fi 名称两处按代码分档改；删掉“任何一项拿不到都会显示‘不可用’”那句；图标那句顺手改。

### V2-F11. 充满预测的采样窗口实际只有约 60 秒，注释写的“10 分钟”是假的；叠加电量整数步进，预测会频繁出不来、出来也乱跳

- 位置：`BatteryDetailView.swift:476-479`（采样）、`:615-622`（斜率）、数据格式 `DeviceInfo.swift:347-353`
- 证据：
```swift
//:476-479 —— 注释说“保留最近 10 分钟、最多 30 个”
levelSamples.append((date: now, level: level))
let cutoff = now.addingTimeInterval(-600)
levelSamples.removeAll { $0.date < cutoff}
if levelSamples.count > 30 { levelSamples.removeFirst(levelSamples.count - 30)}
//:615-622 —— 斜率只用首尾两点
private var levelSlopePerSecond: Double? {
let cutoff = Date().addingTimeInterval(-600)
let samples = levelSamples.filter { $0.date >= cutoff}
guard samples.count >= 3, let first = samples.first, let last = samples.last,
last.date > first.date, last.level!= first.level else { return nil}
return (last.level - first.level) / last.date.timeIntervalSince(first.date)
}
```
2 秒一采，30 个只覆盖约 58 秒，600 秒过滤形同虚设；且电量来自 `batteryLevelText()` 的 `"\(Int(level * 100))%"`，是**整数百分比**。
- 为什么是问题：慢充时 1% 要走 2–4 分钟，60 秒窗口内电量常不动 → `first.level == last.level` → 斜率为 nil → 预测面板反复显示 EmptyNote“电量变化两次后开始预测”，充电中也出不来；反过来，电量恰在两次采样之间跳 1% 时，斜率按 2 秒算出 0.5%/秒，到 100% 只剩“2 分钟”，下两次采样又纠回来，数字来回跳。`levelSubtitle`（:524-529“充满还需/用完还需”）用同一斜率，同样受影响。
- 影响：④ 充满预测和 ② 电量条副标题在真实充电场景下大半时间不可用，可用时数字不可信。
- 修法建议：把上限从 30 改成 300（10 分钟 × 2 秒）或只在电量变化时才存采样；斜率改用全部采样点的最小二乘拟合，别只用首尾两点；预测出不来时 EmptyNote 文案说明“电量 1 分钟内没动，正在等下一步进”。

### V2-F12. 到 100% 的预测是纯线性外推，没有做 80% 后减速；也没有充电上限/优化充电的提示

- 位置：`BatteryDetailView.swift:627-638`（`minutesTo80` / `minutesTo100`）、`:264`（说明文字）
- 证据：
```swift
//:633-638 —— 全程同一斜率
var minutesTo100: Double? {
guard let slope = levelSlopePerSecond, slope > 0,
let current = levelFraction, current < 1.0 else { return nil}
return (1.0 - current) / slope / 60.0
}
```
面板底部只有一句“按当前上升速度估算，80% 后充电变慢，仅供参考。”——文字承认变慢，算式没体现。
- 为什么是问题：规格 §4④ 要求“80% 之后按典型充电曲线估算并注明‘约略’；有充电上限/优化充电时注明‘可能不到 100%’”。线性外推会系统性低估到 100% 的时间（越接近满电误差越大），且用户开了充电上限时预测到 100% 根本到不了。
- 影响：④ 的“到 100% 约 21:30”在 80% 以上基本不准。
- 修法建议：分段算——80% 以前用实测斜率，80% 以后乘一个减速系数（如斜率 ×0.5，或按典型曲线查表），并在脚注写“约略”；充电上限目前无数据源，至少不写死“到 100%”，或等有探测手段再补。

### V2-F13. ⑦“本次充电”缺了规格里的“充入 mAh”，被规格外的“平均功率”顶替了

- 位置：`BatteryDetailView.swift:340-355`（sessionPanel），对照 `MINIWATTS_UI_RESEARCH.md` §4⑦
- 证据：规格写 2×2 是“充入电量 Wh / 充入 128 mAh / 峰值功率 / 本次充电时长”；代码是“充入电量 Wh / 平均功率 / 峰值功率 / 时长”，全文件无 mAh 累计。
- 为什么是问题：规格点名要的量没做；平均功率是 `sessionWh / 时长` 的派生数，本可由前两项心算，信息量低于 mAh。
- 影响：轻微，面板少一项规格内容。
- 修法建议：积分时同步累计 `∫|电流|dt`（`currentAmps` 已有，单位 A×秒/3600 = Ah，再 ×1000 得 mAh），把“平均功率”换成“充入 mAh”。

### V2-F14. “本次充电”随页面关闭清零，不是规格说的“关 App 清零”

- 位置：`BatteryDetailView.swift:415`（`@StateObject private var viewModel`）、`:421-435`（会话状态全在 ViewModel 里）
- 证据：`sessionWh` / `sessionPeakWatts` / `sessionStart` / `hasSession` 都是 `BatteryDetailViewModel` 的属性；页面 pop 后 ViewModel 析构（`deinit` 取消定时器），下次点进“电池详情”就是全新会话。
- 为什么是问题：规格 §4⑦ 写“不做持久化，关 App 清零”。用户进详情页看一眼、回主列表、再点进来，本次充电记录就丢了，与“关 App 才清零”不符。
- 影响：中轻微——充电中途来回进出详情页会丢记录。
- 修法建议：把会话累计放到 App 级共享对象（如主 ViewModel 或单例）里，页面只读它；或页面关闭时不清零、只在 App 退出/下次插上时重置。

---

## 三、隐患（23 条）

### V2-H1. H5 只修了一半：`activeInputModes` 上了主线程，`UIDevice` / `UIScreen` / `UIAccessibility` 还在后台线程

- 位置：`DeviceInfo.swift:136, 141, 348, 357, 584`；`DeviceInfo+DeviceExtras.swift:119-121, 276`；调用方 `ContentView.swift:157-161`（`Task.detached` 调 `collectAll()`）
- 证据：修好的只有一处——`systemSection()` 里 `UITextInputMode.activeInputModes` 包了 `mainSync`（`DeviceInfo+DeviceExtras.swift:105`）。同一次 `collectAll()` 里还在后台线程直接读：`UIDevice.current.name`、`.systemVersion`、`.batteryLevel`、`.batteryState`、`isBatteryMonitoringEnabled = true`（每 2 秒一次，`dx1PowerItem` 里也在后台设）、`UIScreen.main`（`screenSection()`）、`UIAccessibility.isVoiceOverRunning / isBoldTextEnabled / isReduceMotionEnabled`。
- 为什么是问题：UIKit 的主线程规则没变，`UIDevice` 读值实测不崩不等于合规；`isBatteryMonitoringEnabled = true` 是**写**属性，还会触发电池通知，风险比纯读更高；`UIScreen.main` 在 iOS 13+ 的多场景下本就要求主线程。
- 影响：目前 iOS 27.0.1 真机没崩，但属于版本相关的潜在风险，苹果一改就可能在后台线程崩或读到旧值。
- 修法建议：把 `mainSync` 的覆盖面扩大到这几个调用点（设备名/系统版本/电量/状态/屏幕/无障碍三项），或在 `collectAll()` 入口处把这几个值一次性在主线程取好再进后台算。

### V2-H2. 主列表和电池详情页共用同一份 CPU/网速基线，两个 2 秒定时器互相“偷”采样

- 位置：`DeviceInfo.swift:233-234`（`previousCPULoad`）、`:520-522`（`previousNetBytes`）；调用方 `ContentView.swift:163-168` 与 `BatteryDetailView.swift:460-470` 都调 `DeviceInfo.collectDynamic()`
- 证据：`previousCPULoad` / `previousNetBytes` 是全局单例的静态变量，`cpuUsage()` / `networkSpeed()` 每次调用都用它算差值、再用 `defer` 把它更新成自己的采样。主列表每 2 秒调一次 `collectDynamic()`，电池详情页打开后**也**每 2 秒调一次 `collectDynamic()`（哪怕它只要其中 8 个电池项）。两个定时器相位不同，后跑的那个会拿到前一个刚采的基线，`dt` 只有零点几秒甚至 `dt <= 0.05`，直接返回 `nil`。
- 影响：详情页一开，主列表的“CPU 占用”“实时速度”就可能隔一次显示一次“未获得数据”；反过来详情页自己的刷新也会被主列表干扰。不是每次都现形，所以难复现、难定位。
- 修法建议：基线按调用方分开（或 `collectDynamic()` 只算一次、由调用方共享结果）；更彻底的是给详情页一个只读电池的入口（见 V2-H3），别让它每 2 秒跑全量 `collectDynamic()`。

### V2-H3. 没有“只读电池”的入口，详情页每 2 秒跑一次全量采集

- 位置：`DeviceInfo.swift:99-113`（`collectDynamic()` 全量）；`DeviceInfo+DeviceExtras.swift:301-335`（`extraBatteryDynamicValues()`）
- 证据：`BatteryDetailViewModel.refresh()` 调的是全量 `DeviceInfo.collectDynamic()`，里面除了电池 8 项，还跑 CPU（`host_processor_info`）、内存（两次 `host_statistics`）、网络（两次 `getifaddrs`）、传感器/媒体 8 项，然后只取 `section == "电池"` 的 8 项丢掉其余 23 项。
- 影响：每 2 秒多做约 3 倍的无用功，发热和耗电上不划算；也是 V2-H2 基线互偷的根源之一。
- 修法建议：数据层加一个 `collectBatteryDynamic()`（只调 `extraBatteryDynamicValues()` + 电量/充电状态两项），详情页改调它；主列表仍用全量。

### V2-H4. `dx1SmartBatteryProperties()` 每次调用都 `dlopen` + 4 次 `dlsym`，句柄从不 `dlclose`

- 位置：`DeviceInfo+DeviceExtras.swift:227-240`
- 证据：每次 `extraBatteryItems()` / `extraBatteryDynamicValues()` 都重新 `dlopen("/System/Library/Frameworks/IOKit.framework/IOKit")` + 4 次 `dlsym`，且从不 `dlclose`——`dlopen` 同一路径每次引用计数 +1，永不释放。对比同一文件里 `mgCopyAnswerFn` 的做法是 `static let` 只 `dlopen` 一次。
- 影响：每 2 秒（主列表 + 详情页同时开时每秒约 2 次）重复做动态链接查找；引用计数只增不减，长期运行是句柄泄漏（内存本身不随调用增长，但属于不规范的用法）。
- 修法建议：照 `mgCopyAnswerFn` 的样子，把 IOKit 句柄和 4 个函数指针做成 `static let`，只解析一次。

### V2-H5. 反解析链路脆弱：`String(format:)` 无 locale + 六个解析器格式一变全灭且静默失败

- 位置：数据层 `DeviceInfo.swift:309, 409, 425, 576, 578, 597, 599`；`DeviceInfo+DeviceExtras.swift:72, 83, 283, 314-316, 319`；`DeviceInfo+MemoryStorage.swift:123, 128`；解析端 `BatteryDetailView.swift:1091-1127`（`dxBatteryParsePercent/Mah/Watts/Celsius/Volts/Amps`）
- 证据：数据层所有 `String(format: "%.1f…"/"%.2f…"/"%.0f%%")` 都没传 `locale`，默认用当前地区；解析端用的却是 `Double(text.dropLast(...))`，只认 `.` 小数点。六个解析器全是“后缀 + 截掉 + Double/Int”，例如温度 `"28.5°C"` 要求无空格后缀，`dropLast(2)`；电压 `"4.06 V"`、电流 `"-0.63 A"`、功率 `"5.2 W"`、容量 `"3200 mAh"` 同款写法。
- 为什么是问题：① 地区改成德国/法国等用 `,` 作小数点的地区后，数据层会产出 `"4,06 V"`、`"28,5°C"`、`"5,2 W"`，反解析的 `Double("4,06")` 返回 `nil`——电压、电流、温度、功率、健康度、电量在详情页全部变 `nil`，容量条、功率曲线、充满预测一起停摆；而主列表只显示字符串，看起来还正常，问题藏得很深。② 温度格式若改成规格 §2.2 写的 `"38.9 °C"`（带空格），`dropLast(2)` 剩 `"28.5 "`，按 Swift `Double(String)` 的严格文法（不接受首尾空白）会返回 nil——疑似，未实测（本机无 swiftc，建议 Xcode Playground 一行验证 `Double("28.5 ")`）。③ 六个解析器是全页派生值的唯一入口，一个格式漂移会同时灭掉圆环、预测、积分、曲线、容量条（全部变 nil / “未获得数据”），且无任何日志。
- 影响：目前用户是中文地区（`.` 小数点），不触发；但只要一切地区就全坏，且主列表看不出异常。
- 修法建议：数据层所有参与反解析的格式（温度、功率、健康度、电量、电压、电流）统一用 `String(format:locale: Locale(identifier: "en_US_POSIX"), …)`；解析端先 `trimmingCharacters`、用字符集剥掉单位后缀再转数字。修一边即可，两边都修最稳。更彻底的是数据层直接给数值接口，别从格式化字符串反解析。

### V2-H6. H15 只给电流取了绝对值，电压没判，电压异常时功率仍可能是负数或 0

- 位置：`DeviceInfo+DeviceExtras.swift:275-289`
- 证据：
  ```swift
  let watts = abs(Double(amperage)) * Double(voltage) / 1_000_000.0
  let value = String(format: "%.1f W", watts)
  ```
  只 `abs` 了电流，没碰电压；也没判 `voltage <= 0` / `amperage == 0`。电压正常恒为正（约 3700–4400 mV），所以今天不触发；但传感器读数 glitch 时电压为负或 0，功率会显示 `"-0.5 W"` 或 `"0.0 W"`。
- 影响：小概率出现负瓦数显示，与 H15 要修的问题同款。
- 修法建议：`guard voltage > 0, amperage != 0 else { return (label 按 batteryState, "未获得数据") }`，或 `watts = abs(Double(amperage) * Double(voltage)) / 1e6`。

### V2-H7. “可用内存”没算 `speculative_count`，系统性偏小；内存压力的分母也不完整

- 位置：`DeviceInfo.swift:434-449`（`freeMemory() = free + inactive`）；`DeviceInfo+MemoryStorage.swift:134-151`（`dx2MemoryPressureText`，分母 `free+active+inactive+wire+speculative`）
- 证据：`freeMemory()` 的注释写“可用内存 = 空闲页 + 非活跃页”，没算可回收的 `speculative_count`（推测性读入页）；压力的分母里有 `speculative`，分子却只有 `free+inactive`，两处对同一组页的口径不一致；`purgeable_count` 两处都没算。
- 为什么不确定：苹果没有公开“可用内存”的官方定义，`free+inactive` 是常见口径之一，`speculative` 该不该算没有定论；只能说按这个口径，可用内存会比系统“活动监视器”式的可用值偏小几十到几百 MB。所以写“疑似”，不是定论。
- 影响：用户会觉得可用内存比实际少；压力等级（35%/15% 阈值本身也是拍脑袋的估算值，注释已写明“估算”）与可用内存的口径打架。
- 修法建议：要么两处口径统一成 `free+inactive+speculative`（并在文案注明口径），要么保持现状但在“可用内存”行加“（估算）”说明；阈值 35%/15% 注明来源或改为系统 `memorypressure` 事件的定性档。

### V2-H8. 存储三行是三次独立快照，“已用 + 可用”可能对不上“总容量”

- 位置：`DeviceInfo.swift:384-404`（`storageValues()` 每调一次做一次 `resourceValues`）
- 证据：`storageTotalText()`、`storageUsedText()`、`storageAvailableText()` 各自调一次 `storageValues()`，三次 `resourceValues(forKeys:)` 不在同一时刻；`storageUsedText()` 内部倒是同一次快照算的 `total - available`，但它用的那次快照与另两行显示的不是同一次。
- 影响：容量在刷新的瞬间有写入时，三行数字加起来差几百 MB，用户会觉得算错了；平时不变，基本看不出来。
- 修法建议：`storageSection()` 里调一次 `storageValues()`，三行共用同一份 `(total, available)`。

### V2-H9. 运营商双卡拼接顺序不固定，两次刷新可能“移动、联通”变“联通、移动”

- 位置：`DeviceInfo+NetworkExtras.swift:164-179`（`dx3CarrierName()`）
- 证据：
  ```swift
  for carrier in providers.values {   // 字典 values，顺序不保证
      if let name = carrier.carrierName, !name.isEmpty, !names.contains(name) { names.append(name) }
  }
  return names.joined(separator: "、")
  ```
  上一版 F5 修了“只取第一个、可能取到副卡”，改成全列出来是对的，但没固定顺序。
- 影响：双卡用户每 2 秒刷新（运营商不在动态刷新里，实际只影响下拉刷新/重进）时顺序可能来回跳，看着像数据不稳定。
- 修法建议：按 `serviceSubscriberCellularProviders` 的 key 排序后再拼，或按名字排序。

### V2-H10. MAC 地址的兜底分支写死了“没有权限”，读不到和接口不存在也被当成权限问题

- 位置：`DeviceInfo+NetworkExtras.swift:122-155`（`dx3MACAddress()`）
- 证据：`getifaddrs` 失败、`sdl_alen != 6`、越界检查失败、循环完没找到 `en0`，四处都 `return "没有权限"`。其中只有“读到占位值 `02:00:00:00:00:00`”那处是真隐私扣留，其余三处是“没读到数据”。
- 影响：与 V2-F5 同款文案错位，但触发概率低（`en0` 几乎总在），所以排隐患不排功能错。
- 修法建议：占位值那处保留“没有权限”，其余三处改“未获得数据”。

### V2-H11. 详情页定时器与主列表定时器双跑，且详情页无视“实时刷新”开关

- 位置：`BatteryDetailView.swift:440-451`（`BatteryDetailViewModel.init` 的 refreshTask）、`:456-467`（`refresh()`）；`ContentView.swift:133-138, 145-160`（主列表定时器）
- 证据：
  ```swift
  // BatteryDetailViewModel：自己的 2 秒定时器，只判断 isAppActive，没有 liveRefreshEnabled
  refreshTask = Task { [weak self] in
      while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 2_000_000_000)
          guard let self else { return }
          if self.isAppActive { await self.refresh() }
      }
  }
  // refresh() 调的是全量 collectDynamic()，只取 section == "电池" 的项
  ```
  主列表的 `SystemInfoViewModel` 不随 NavigationLink 跳转销毁（`@StateObject` 在 `ContentView` 里），其定时器在详情页打开时继续跑。`liveRefreshEnabled` 在 `BatteryDetailView.swift` 全文件 grep 为 0。文件头注释自己也承认：“详情页打开时主列表定时器还在跑，collectDynamic() 每 2 秒调两次”。
- 为什么是问题：(1) 每 2 秒两次全量 `collectDynamic()`——每次都含 IOKit 电池读 + 传感器读 + 网络/内存读，详情页那次还丢弃了非电池的全部结果，纯浪费；(2) 两处定时器都每 2 秒调传感器 `dx4NoteRead()`，传感器 5 秒闲置停表在前台永远不成立（见 V2-H12）；(3) 用户在主列表关掉“实时刷新”后，进详情页仍每 2 秒刷新——开关被绕过。
- 影响：耗电翻倍风险；用户关掉实时刷新后详情页仍在后台采样（功率采样、充电积分都在跑）。
- 修法建议：详情页复用主列表的刷新结果（或把 `liveRefreshEnabled` 传进详情页 ViewModel）；至少让详情页定时器同样受开关门控；`refresh()` 只读电池项，别调全量 `collectDynamic()`。进详情页时暂停主列表定时器（或两页共用一个每 2 秒的发布源）。

### V2-H12. 传感器 5 秒闲置停表在前台永远不成立，“省电”设计名存实亡

- 位置：`DeviceInfo+SensorsMedia.swift:331-333`（`dx4SensorMonitor` 类注释“超过 5 秒没人读就停掉全部更新（省电）”）、`:387-396`（`dx4NoteRead` 每次读都刷新 `lastReadTime`）
- 证据：`dx4NoteRead()` 每次被读都把 `lastReadTime` 设为现在；主列表 2 秒定时器（默认开）在前台每 2 秒读一次传感器，`dx4StopIfIdle()` 的 `>= 5.0 秒` 条件永远不成立。`ContentView.swift:125-130` 的 `scenePhase` 暂停只解决了**后台**那一半；前台只要 App 开着，CoreMotion 就一直在采。
- 为什么是问题：停表机制的设计前提是“没人读”，但默认开的 2 秒定时器本身就是永不停的读者。注释宣称的省电效果在默认配置下不存在。
- 影响：持续采运动数据、持续耗电；与 `NSMotionUsageDescription` 里“不会后台持续采集”的说法放在一起看，前台持续采集也未向用户说明。
- 修法建议：要么接受现实、把注释改成“实时刷新开着时持续采集，关掉/进后台 5 秒后停”；要么让传感器读数只在传感器分组可见时才参与定时刷新（需 ContentView 配合传可见性）。

### V2-H13. `dx4BluetoothManager` 的 `lazy var` 不是线程安全的，并发首次访问会建出两个 CBCentralManager

- 位置：`DeviceInfo+SensorsMedia.swift:243-247`
- 证据：
  ```swift
  private final class dx4BluetoothManager {
      static let shared = dx4BluetoothManager()
      private lazy var centralManager = CBCentralManager()
  ```
  `dx4BluetoothStateText()` 在 `collectAll()` 和 `collectDynamic()` 里被调，两者都跑在 `Task.detached` 后台线程；下拉刷新与 2 秒定时器可能并发执行，两个线程可同时触发 `lazy var` 首次初始化。Swift 的 `lazy` 存储属性没有同步保护（与 `static let` 的 dispatch_once 语义不同）。
- 为什么是问题：并发初始化可能建出两个 `CBCentralManager` 实例（一个被丢弃），并伴随数据竞争；`CBCentralManager()` 初始化本身也不是设计给并发调的。最坏情况是权限弹窗逻辑走两个实例（iOS 只弹一次，影响有限），但数据竞争属于未定义行为。
- 修法建议：改成 `private let centralManager = CBCentralManager()`（初始化时建好，`static let shared` 的初始化本身就是线程安全的），或用 `NSLock`/串行队列保护首次创建。

### V2-H14. `dx5AppSize` 的 10,000 上限按“条目”计数且会让大 App 掉出前 20

- 位置：`DeviceInfo+InstalledApps.swift:196-214`（`dx5AppSize`）、`:227-238`（先算大小、排完序才取前 20）
- 证据：
  ```swift
  while let url = enumerator.nextObject() as? URL {
      fileCount += 1
      if fileCount > 10_000 { return nil }   // ← 目录也计数，且超限直接按算不出来
  }
  ```
  ```swift
  let sorted = unique.sorted { ($0.size ?? -1) > ($1.size ?? -1) }  // 大小未知排最后
  let top = Array(sorted.prefix(20))
  ```
- 为什么是问题：(1) `fileCount` 对枚举器吐出的每一项都 +1，**目录也算**，注释写的“最多枚举 10,000 个文件”不准确，一个目录多的大 App 更容易撞线；(2) 撞线返回 nil → 排序时按 -1 处理 → 一个实际最大的游戏类 App（bundle 内文件常超 10,000）会被排到最后、**挤出前 20**，而“前 20 按大小排序”的榜单因此是错的；(3) 上一版 H4 的结构问题还在：仍是每个 App 先全量算大小再截断，只是单 App 有了上限，越狱可读环境下首次加载仍是几百个 App × 枚举。
- 影响：越狱环境下“已安装 App”前 20 榜单可能漏掉最大的 App；首次加载仍可能拖几秒。
- 修法建议：目录不计入上限（只计文件）；超限时别返回 nil，改用已累加的部分和并标注“约”，或先按 bundle 目录的 `totalFileAllocatedSize` 粗排、只对前 20 候选精算。

### V2-H15. 已安装 App 每次刷新都 `dlopen` 且永不 `dlclose`

- 位置：`DeviceInfo+InstalledApps.swift:71-81`（`dx5AppsFromLSApplicationWorkspace`）
- 证据：每次调都 `dlopen("/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_NOW)`，函数返回前没有任何 `dlclose(handle)`，句柄也不保存。每次下拉刷新/每 2 秒定时器不调它（只在 `collectAll` 里调），所以增长速度是每次全量刷新一次。
- 为什么是问题：`dlopen` 同一库会增加引用计数，永不释放等于每次刷新都泄漏一次引用计数；库本身常驻内存无实际增长，但属于不规范的资源管理，且与 `DeviceInfo+DeviceExtras.swift` 里 IOKit/MobileGestalt 的同类 `dlopen`（同样不 `dlclose`）是同一习惯。
- 影响：极小（引用计数泄漏，无内存增长），但每次全量刷新都重复 `dlopen`+`dlsym` 也没必要。
- 修法建议：把句柄和 `objc_getClass` 函数指针做成 `static let` 懒初始化一次；或在返回前 `dlclose`（注意 `dlsym` 到的类指针在库卸载后失效，static 化更稳妥）。

### V2-H16. `NSMotionUsageDescription` 文案“仅在‘传感器’分组刷新时读取”不准确

- 位置：`Info.plist`，`NSMotionUsageDescription`
- 证据：文案是“用于显示加速度计和陀螺仪的实时读数。仅在‘传感器’分组刷新时读取，不会后台持续采集。”但 `sensorsMediaDynamicValues()`（`SensorsMedia.swift:107-118`）把 5 个传感器项都放进 2 秒动态刷新，主列表定时器每 2 秒读一次——无论用户是否在看传感器分组、无论传感器分组是否在屏幕内。且 V2-H12 已说明前台是持续采集。
- 为什么是问题：“仅在传感器分组刷新时”暗示按需读取，实际是每 2 秒无条件采；“不会后台持续采集”现在是对的（scenePhase 暂停），但前台持续采集未说明。
- 修法建议：改成“用于显示加速度计、陀螺仪等传感器的实时读数。实时刷新开启时每 2 秒读取一次；App 进入后台后停止采集。”

### V2-H17. App 大小无 KB 档：小于 1 MB 的 App 显示“0.0 MB”/“0.1 MB”

- 位置：`DeviceInfo+InstalledApps.swift:275-281`（`dx5FormatAppSize`）
- 证据：
  ```swift
  if bytes >= 1_000_000_000 { return String(format: "%.1f GB", ...) }
  return String(format: "%.1f MB", Double(bytes) / 1_000_000.0)  // <1 MB 无 KB 档
  ```
  一个 50 KB 的小 App 显示“0.1 MB”，5 KB 的显示“0.0 MB”，两个大小差 10 倍的 App 看起来几乎一样。
- 修法建议：补一档 `< 1_000_000` 时显示“X KB”（整数 KB）。

### V2-H18. Hero 的 Pill 行是不会换行的 HStack，与规格要求的 FlowRow 自动换行不符

- 位置：`BatteryDetailView.swift:126-136`，注释原文“状态 Pill 行（最多 3 个，一行放得下，不用自动换行布局）”
- 证据：规格 §4① 明确写“圆环下方一排 Pill（`FlowRow` 自动换行）”，§2.9 也写了 `FlowRow` 是手写 `Layout`；代码是普通 `HStack(spacing: 6)`，`MWPill` 无 `lineLimit` / `minimumScaleFactor`。
- 为什么是问题：320pt 宽老机型上 3 个 Pill（充电状态 + 低电量模式 + 温度）加面板边距已接近占满；开大字体（Dynamic Type）后必溢出/截断；`stateText` 为“未获得数据”时更长。
- 影响：小屏/大字体下 Pill 溢出面板边缘。iPhone 14/15（390pt 起）默认字体下能放下，所以是隐患不是必现。
- 修法建议：按规格补一个 iOS 16 可用的 `FlowRow`（`Layout` 协议）自动换行，或至少给 Pill 加 `lineLimit(1)` + `minimumScaleFactor`。

### V2-H19. 电池电流的放电颜色与规格不符（轻微；规格本身前后矛盾，需定一下）

- 位置：`BatteryDetailView.swift:176-180`
- 证据：
  ```swift
  color: viewModel.currentAmps.map { $0 >= 0 ? MWColor.battery : MWColor.loss } ?? .secondary
  ```
  规格 §4② 写的是“`InstantAmperage` 绝对值，充电为正绿色、放电为负默认色”——前半句说绝对值、后半句说放电为负，本身矛盾；代码显示的是带符号负值（与数据层 `extraBatteryDynamicValues()` 的 `"%.2f A"` 有符号格式一致，这边是对的），但放电用了琥珀色 `MWColor.loss` 而非规格说的“默认色”。
- 影响：纯显示口径问题。
- 修法建议：Suzuki 定一下：放电电流显示 `-0.63 A` 琥珀，还是 `0.63 A` 默认色；定完把规格 §4② 那句改一致。

### V2-H20. 充电状态读不到（“未获得数据”）时，整页按“放电”处理

- 位置：`BatteryDetailView.swift:520`（`isCharging`）、`:562-566`（`powerLabel`）
- 证据：`var isCharging: Bool { stateText == "充电中" || stateText == "已充满" }`；`batteryStateText()` 在 `.unknown` 时返回“未获得数据”（`DeviceInfo.swift:356-367`）。此时 `isCharging == false`，曲线变琥珀、放电功率格子亮起、分流条走放电分支——只要 IOKit 功率读数还在，就会显示成在放电。
- 为什么是问题：`UIDevice.batteryState` 读不到不等于没充电；方向相关的全部派生值都被带偏。
- 影响：低概率（UIDevice 状态通常能读到），但一旦出现就是整页方向性误导。
- 修法建议：`isCharging` 改成三态（充电 / 放电 / 未知），未知时方向相关格子显示“—”，不默认放电。

### V2-H21. 充电中但功率拿不到时，“本次充电”显示 0.00 Wh / 0.00 W 而不是“未获得数据”

- 位置：`BatteryDetailView.swift:343-349`（`dxFormatPowerValue(viewModel.sessionWh)` / `sessionPeakWatts`，无 nil 分支）
- 证据：`sessionWh` / `sessionPeakWatts` 是非可选 Double，初始 0；积分只在 `powerWatts != nil` 时才加（:500），功率一直拿不到时两者永远是 0，面板显示“充入电量 0.00 Wh、峰值功率 0.00 W”，而同一页其他拿不到的项都显示“—/未获得数据”。
- 影响：轻微误导（0.00 像测到了没充进去）。
- 修法建议：功率拿不到时这两格显示“—”，或 `sessionWh` 改可选。

### V2-H22. 充电时“系统”节点置灰，实际充电时系统也在耗电；放电时 Y 轴上限固定 5，曲线压在底部

- 位置：`BatteryDetailView.swift:188-190`（系统节点 `active: !isCharging && powerWatts != nil`）、`:705-712`（`chartYDomain`：`hi = max(5, maxV * 1.25)`）
- 为什么是问题：① 三节点流向里充电时只有充电器→电池亮，系统灰掉，暗示系统零耗电，与事实不符（只是输入功率未知、拆不出分流）；② 放电时采样全是负值，`hi` 仍取 5，域如 `-6.5...5`，曲线只占下半截，上半截全空。
- 影响：纯视觉/示意问题。
- 修法建议：系统节点充电时也亮（或加脚注说明“输入未知、负载未拆分”）；Y 轴上限放电时按 `max(1, |minV| * 1.25)` 取，不固定 5。

### V2-H23. 首次加载空态下不能下拉刷新

- 位置：`ContentView.swift:75`（`.refreshable` 只在 `sections` 非空的 else 分支里）
- 证据：`sections.isEmpty` 时只显示 `ProgressView`，没有 `.refreshable`；若首次 `collectAll()` 卡住（网络检测最多等 2 秒），用户无法手动触发重刷，只能等或杀进程。
- 影响：轻微。
- 修法建议：把 `.refreshable` 提到 `VStack` 层，或空态也给一个重试按钮。

---

## 四、上一版 26 条逐项核对结果

| 上一版条目 | 现状 |
|---|---|
| C1 perform 无 responds 保护 | **已修**：唯一一处直接 `perform` 在 `dx5SafePerform` 内部（`InstalledApps.swift:55`）；6 处调用点全部走 `responds(to:)` 判断 |
| F1 蓝牙首次“不可用”且不更新 | **已修**：蓝牙开关状态在 `sensorsMediaDynamicValues()` 8 项里，2 秒刷新能读到授权后的真实值；但 `lazy var` 线程安全见 V2-H13 |
| F2 传感器首屏全“不可用” | **未真修**，见 V2-F8 |
| F3 相对海拔/电池/内存补充项不进动态刷新 | **已修**：相对海拔已进动态刷新；电池 8 项、内存 5 项已进动态刷新 |
| F4 网速含 lo0、IP 取第一个 | **已修一半**：lo0 跳过、`en0` 优先 IPv4 已在源码里；但同一接口重复计数未修，见 V2-F1 |
| F5 双卡运营商只取第一个 | **已修**：改成全列出来去重拼接；但顺序不固定，见 V2-H9 |
| F6 备份 SHA 缺失默认通过 | **作废**：MobileGestalt 文件已删 |
| F7 恢复原值无备份门控 | **作废**：MobileGestalt 文件已删 |
| H1 传感器启动竞态 | **已修**：启动/停止全在 `stateQueue` 串行队列内，`lastReadTime`/`isRunning` 读写一致在队内；`stopWorkItem` 用 `NSLock` 保护；未发现锁与队列的嵌套死锁路径 |
| H2 定时器致 5 秒停表失效 | **只修一半**：后台暂停已加（scenePhase → isAppActive），前台双跑与停表永不成立见 V2-H11、V2-H12 |
| H3 MobileGestalt 写交错 | **作废**：MobileGestalt 文件已删 |
| H4 App 全量算大小 | **只缓解未根治**：单 App 上限 10,000，但仍先全算再取前 20；上限计数与榜单副作用见 V2-H14 |
| H5 collectAll 后台线程调 UIKit | **只修一半**：`activeInputModes` 上了主线程，`UIDevice`/`UIScreen`/`UIAccessibility` 还在后台，见 V2-H1 |
| H6 InfoItem 每次换 UUID | **已修**：`InfoItem.id` 改成 `label` |
| H7 首次加载无加载提示 | **已修**：两页都有 `ProgressView("正在加载…")` 占位 |
| H8 开关无障碍标签 | **已修**：Toggle 有 `.accessibilityLabel("实时刷新")` |
| H9 版本号 1.3 未升版 | **已修**：Info.plist 与 pbxproj 四处均为 1.5 |
| H10 appiconset 多余 JSON | **已修**：appiconset 目录里已无 media-generation JSON；但仓库根目录仍有未跟踪的 `icon-options/`、`icon-options-v2/`、`icon-options-v3/`、`icon-random/`（含同类 JSON 与 webp），不进包，只算杂物 |
| H11 armv7 | **已修**：Info.plist 已无 `UIRequiredDeviceCapabilities` |
| H12 注释写错 | **已修**：`dx4SensorMonitor` 类注释已改成“读 CoreMotion 必须配 NSMotionUsageDescription，缺了会被 TCC 直接杀进程” |
| H13 删备份后未重启又改键 | **作废**：MobileGestalt 文件已删 |
| H14 CacheVersion 只按 String 取 | **作废**：MobileGestalt 文件已删 |
| H15 充电功率可能显示负瓦数 | **已修**：电流取 `abs`；但电压没判，见 V2-H6 |
| H16 machineIdentifier 第二次 sysctl 不检查返回值 | **已修**：`DeviceInfo.swift:166` 已检查 |
| H17 safeAreaInset 96pt 估算 | **已无**：`ContentView.swift` 全文无 `safeAreaInset`，主列表不再留 96pt |
| H18 低版本玻璃卡片无背景 | **已修**：低版本回落给了 `secondarySystemGroupedBackground` 背景 |

---

## 五、本次核对确认无问题的地方（值得交代的）

- **Erosion 删除干净**：`MobileGestalt.swift` 与 `MobileGestaltView.swift` 已不存在；`project.pbxproj` 全文 grep `MobileGestalt` 零命中；10 个 `.swift` 全部在 `PBXSourcesBuildPhase` 与 `PBXFileReference` 里，无缺失、无多余；`ContentView.swift` 无 `TabView`、无“配置”入口；剩余引用仅三处，均属允许/历史说明（`DeviceInfo+DeviceExtras.swift:127-168` 有意的只读查询、README 两处 MobileGestalt 实时查询说明、ContentView 删除说明注释）。
- **mgQueryLiveRaw 补回正确**：`MGCopyAnswer` 按 CF 的 Create/Copy 规则返回 +1，`takeRetainedValue()` 交给 ARC 是正确用法，不会重演 IOKit 二次释放（那次崩是因为 `IOServiceGetMatchingService` 会**消耗** matching 字典，两者不可类比）；`dlopen` 失败时才回落 `RTLD_DEFAULT`；`private static let` 初始化线程安全；空 key 有保护；模拟器返回 nil →“未获得数据”。
- **IOKit 二次释放无复发路径**：`dx1SmartBatteryProperties()` 里 matching 字典 `takeUnretainedValue()`、服务 `defer` 释放、属性字典 `takeRetainedValue()`，所有权规则与注释一致。
- **C1 已修**：6 处 `perform()` 全部走 `dx5SafePerform` 的 `responds(to:)` 判断。
- **AppIcon**：9 个尺寸齐全，实测像素与 `Contents.json` 声明一一对应（1024、40、60、58、87、80、120、120、180，均为 RGB 无 alpha）；1024 图目视确认是**发光圆环新图标**（黑底白环+青色辉光），不是旧仪表盘。
- **配置**：部署目标 iOS 16.0；Swift 5.0；Bundle ID `com.suzuki.systeminfo`；`AccentColor.colorset` 存在；`UILaunchScreen` 空 dict 在；`CFBundleDisplayName` = 系统信息；支持方向 Portrait + LandscapeLeft + LandscapeRight；`UIApplicationSupportsMultipleScenes` = false。
- **电池页 9 段核对通过的部分**：① Hero（232pt、280° 开口、57 刻度、单弧=电量、圆心 52pt 大字）与规格一致；② 电池面板（BarRow + 电压/电流/温度三列）与数据层格式一致；③ 功率流（输入功率/效率显示 —，无编造数字）；⑤ 容量对照（三行 BarRow、健康度分档）对；⑥ 温度状态（26pt 图标 + 24pt 大字 + 6pt 严重度条）对；⑦ 积分（按实际间隔、>10 秒断档不累计、插上清零/拔掉保留）对；⑧ 曲线（`count >= 2` 才画、环形缓冲 90 个、Y 轴域永不退化）对；⑨ 详情行（6 行顺序与 `extraBatteryItems()` 一致）对。`MWColor` 浅/深两套 hex 齐全；玻璃只在 Hero 面板、开关卡片、分享按钮，全部包在 `#available(iOS 26, *)` 里；数字多处 `.monospacedDigit()`；内容限宽 760pt 居中。
- **文案规则抽查**：A 线 4 个文件里除蜂窝信号强度外，没有任何一处返回“不可用”；环境光、CPU 频率/温度、静音状态固定“不可用”正确（无公开 API）；传感器无缓存时“没有权限/未获得数据”分档正确；已安装 App 拿不到时整组“需要越狱才能查看”与 README 一致。
- **数据准确性**：电量 `"95%"` 用 `Int()` 截断（99.9% 显示 99%，小算错，见下）；健康度 `Max/Design` 不钳制 100%，新电池 `Max > Design` 时会显示 103%（疑似，详情页 `healthFraction` > 1.0，容量条可能溢出——未列为正式条目，因无真机证据，建议顺手钳制到 100%）。

## 六、疑似（证据不足，未列为正式条目）

- **CBCentralManager 在后台线程创建**：`dx4EnsureCreated()` 由 `Task.detached` 后台线程触发。苹果文档未明文禁止非主线程创建（queue 为 nil 时回调走主队列），且真机 1.4 未报蓝牙相关崩溃；但 CoreBluetooth 的惯例是主线程创建，存在版本相关风险的可能。建议首次创建时 `DispatchQueue.main.sync` 跳主线程创建一次，或在注释里写明依据。
- **`dx4MotionDenied()` 的共享开关假设**：用 `CMMotionActivityManager.authorizationStatus()` 判断 CMMotionManager 是否被拒，依据是两者共用 kTCCServiceMotion 开关（代码注释所写）。该假设未在真机日志里验证过；若假设不成立，被拒用户将一直看到“未获得数据”而非“没有权限”。影响小，建议真机验证一次即可。
- **健康度超 100%**：新电池 `MaxCapacity > DesignCapacity` 时健康度显示 103%，详情页 `healthFraction` > 1.0，容量条可能溢出。无真机证据，建议顺手钳制到 100%。
- **电量截断**：`"95%"` 用 `Int(level * 100)` 是截断不是四舍五入，99.9% 显示 99%。影响极小，建议改 `Int((level * 100).rounded())`。
- **设备颜色**：`dx1MGValueString` 对非字符串值用 `String(describing:)` 原样显示，若 `DeviceColor` 返回的是数字，界面会显示一个数字而不是颜色名；没证据表明它真是字符串，建议真机看一眼该键的实际类型再定。

---

## 七、最严重的 5 条（按影响排序）

1. **V2-F1**——实时网速把同一接口算 2–3 遍，显示值虚高 2–3 倍（主列表人人可见的算错，修法明确：按接口名去重）。
2. **V2-F11**——充满预测的采样窗口实际只有约 60 秒（注释写 10 分钟是假的），叠加电量整数步进，预测大半时间出不来、出来也乱跳（电池页 ④ 的核心功能基本不可用）。
3. **V2-F2**——电压/电流刚加上，主列表却永远不显示，分享文本里也没有（新功能只做了一半；需 Suzuki 定是补静态项还是只给详情页）。
4. **V2-H11**——详情页定时器与主列表定时器双跑，且无视“实时刷新”开关（每 2 秒两次全量采集 + 开关被绕过，耗电翻倍风险）。
5. **V2-F8**——F2 未真修：传感器首屏仍 5 项全“未获得数据”（上一版说修了，实际没修，首屏行为与修前完全一样）。

## 八、修法优先级建议

1. 先修 **V2-F1（网速去重）、V2-F11（预测窗口改 300 + 最小二乘拟合）、V2-F2（电压/电流补静态项，需 Suzuki 定方案）、V2-F3（读不到时的默认标签）**——四条都是用户可见的功能错，修法都明确。
2. 再修 **V2-H11/H2/H3（定时器双跑、基线互偷、只读电池入口）、V2-H5（locale + 反解析加固）、V2-H4（IOKit 句柄缓存）**——每 2 秒高频触发的隐患。
3. V2-F5（Wi-Fi 文案）、V2-F4（IPv6 全局优先）、V2-F9/V2-H16（蓝牙/运动权限文案）、V2-F10（README 同步）一起修，都是文案/过滤类小改。
4. V2-C1/V2-C2、V2-H7/V2-H10、V2-F7 是防御性/低频项，可随下一版顺手修，不用单独发版。
