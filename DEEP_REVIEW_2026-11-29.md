# 「系统信息」SystemInfo 深度复查报告

- 复查日期：2026-11-29 21:0x
- 复查范围：`~/workspace/SystemInfo/SystemInfo/` 全部 10 个 .swift 文件（3,378 行）+ Info.plist + Assets.xcassets + `SystemInfo.xcodeproj/project.pbxproj`
- 复查方式：逐文件、逐函数通读源码；每条问题均有文件名 + 行号/函数名证据，查不到的按没有处理
- 结论：没有已触发的必现崩溃；**会崩 1 条（潜在）、功能错 7 条、隐患 18 条，共 26 条**。另确认 4 个已知旧 bug 确实修好、3 处新改动已在源码里

## 总览

| 分级 | 数量 | 说明 |
|---|---|---|
| 会崩 | 1 | 潜在崩溃（私有 selector 未保护），iOS 27.0.1 上尚未触发 |
| 功能错 | 7 | 显示错、算错、逻辑错，用户可见 |
| 隐患 | 18 | 竞态、性能、权限、配置、注释误导 |
| 已确认修好的旧 bug | 4 | 逐项核对源码，均已修好 |
| 本次新改动确认 | 3 | 开关移出 List、CFBundleDisplayName、新 AppIcon，均已在源码里 |

---

## 一、会崩（1 条）

### C1. 已安装 App 走私有接口时 `perform()` 没有 `respondsToSelector` 保护，selector 不存在会直接抛异常崩溃

- 位置：`DeviceInfo+InstalledApps.swift:70, 77, 89, 93, 95, 97`，`dx5AppsFromLSApplicationWorkspace()`
- 证据：
  ```swift
  // :70
  guard let workspace = workspaceClass.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject else { ... }
  // :77
  if let value = workspace.perform(NSSelectorFromString(selectorName))?.takeUnretainedValue() as? [AnyObject], ...
  // :89/:93/:95/:97
  proxy.perform(NSSelectorFromString("bundleIdentifier")) / ("localizedName") / ("bundleURL") / ("applicationBundleURL")
  ```
  六处 `perform()` 之前都没有判断 `responds(to:)`。`NSObject.perform` 遇到对象不响应的方法会抛 `NSInvalidArgumentException`（unrecognized selector），Swift 侧无 `@try` 兜底，直接 SIGABRT。目前用的 7 个 selector（`defaultWorkspace`、`allApplications`、`allInstalledApplications`、`bundleIdentifier`、`localizedName`、`bundleURL`、`applicationBundleURL`）在 iOS 16–27 上都存在，所以 iOS 27.0.1 真机上没触发；但这是私有接口，苹果任一版本改名/删掉其中一个，`installedAppsSection()` 在后台线程里一调就崩。
- 修复方向：每个 `perform()` 前先 `responds(to:)` 判断，不响应就返回 nil 走下一条路。

---

## 二、功能错（7 条）

### F1. 蓝牙“开关状态”首次必显示“不可用”，且之后永远不自动更新

- 位置：`DeviceInfo+SensorsMedia.swift:74-79`（`bluetoothSection()`）、`:86-99`（`sensorsMediaDynamicValues()`）、`:193-203`（`dx4BluetoothStateText()`）、`:207-227`（`dx4BluetoothManager`）
- 证据：`dx4BluetoothManager.centralManager` 是 `lazy var`，第一次读 `state` 时 `CBCentralManager()` 刚创建，`state` 恒为 `.unknown` → `dx4StateText()` 返回“不可用”。而蓝牙**不在** 2 秒动态刷新里（`sensorsMediaDynamicValues()` 只有 6 项：亮度/当前音量/加速度/陀螺仪/磁力计/气压，无蓝牙），所以这个“不可用”会一直挂到用户手动下拉刷新才重读。注意：只有 `CBCentralManager.authorization == .allowedAlways` 时才会走到这里；首次安装授权是 `.notDetermined`，显示的是“需要授权”——所以这条在用户去“设置”里授予蓝牙权限后的下一次启动才会现形。
- 修复方向：蓝牙状态加进 2 秒动态刷新；首次读到 `.unknown` 时返回“不可用”不变，但下一次刷新能读到真实值。

### F2. 传感器分组首次打开 5 项全显示“不可用”，要等 2 秒后才出值

- 位置：`DeviceInfo+SensorsMedia.swift:52-66`（`sensorSection()`）、`:270-310`（各 `dx4*Text()`）
- 证据：`sensorSection()` 读的是 `dx4SensorMonitor` 单例缓存。首次调用时 `dx4NoteRead()` 才启动更新，缓存还是空的，`guard let ... else { return "不可用" }`，5 项（加速度/陀螺仪/磁力计/气压/相对海拔）全是“不可用”；第一次回调 0.5 秒后才有值，但界面要等 2 秒定时器触发 `refreshDynamic()` 才刷出来。首次进 App 看到的传感器分组是全“不可用”，容易被当成传感器坏了。
- 修复方向：`collectAll()` 里启动传感器后等首个回调到达（或先同步取一次 `motionManager.accelerometerData` 等现成值）再拼分组。

### F3. “相对海拔”、电池补充项、内存细分项不参与动态刷新，首次值之后一直是旧值

- 位置：`DeviceInfo+SensorsMedia.swift:86-99`；`DeviceInfo.swift:113-122`（`collectDynamic()` 共 18 个）
- 证据：`sensorsMediaDynamicValues()` 只有 6 项，没有“相对海拔”；`extraBatteryItems()` 的容量/温度/充电功率/健康度、`extraMemoryItems()` 的非活跃/联动/内存压力也只在 `collectAll()` 里算一次。开着实时刷新时，这些项的值永远停在首次打开那一刻——比如充电功率在插上充电器后不会自己变出来。
- 修复方向：把“相对海拔”和电池补充项、内存细分项补进动态刷新（或在文案上注明它们只在下拉刷新时更新）。

### F4. 实时网速把回环接口 lo0 的流量也算进去了；“IP 地址”取的是全部接口第一个 IPv4，未必是 Wi-Fi 的

- 位置：`DeviceInfo.swift:498-522`（`networkBytes()`）、`:448-493`（`ipAddress()`）
- 证据：`networkBytes()` 遍历 `getifaddrs` 时对每个接口的 `ifa_data` 直接累加，没有跳过 `lo0`；本机回环流量（比如 App 内进程间走回环的流量）会虚增下行/上行速度。`ipAddress()` 同样只跳过 `lo0`，取第一个 IPv4——开着 VPN 或用蜂窝时，第一个可能是 utun/pdp_ip0 的地址，不是 Wi-Fi 地址。
- 修复方向：`networkBytes()` 跳过 `name == "lo0"` 的接口；`ipAddress()` 优先取 `en0` 的 IPv4，拿不到再回落到第一个。

### F5. 双卡时“运营商”只取 `providers.values.first`，可能显示副卡的运营商

- 位置：`DeviceInfo+NetworkExtras.swift`，`dx3CarrierName()`
- 证据：`CTTelephonyNetworkInfo().serviceSubscriberCellularProviders` 是字典，`.values.first` 的顺序不保证是主卡；双卡用户看到的运营商可能是副卡那家。
- 修复方向：双卡时把两个运营商都拼出来（如“移动、中国联通”），或注明取的是第一张卡。

### F6. 原厂备份的 SHA-256 校验文件缺失时，界面仍显示“已有（校验通过）”——根本没校验

- 位置：`MobileGestalt.swift:447-458`，`refresh()` 里备份校验分支
- 证据：
  ```swift
  if let savedHexData = try? Data(contentsOf: MGPath.backupSHA256URL),
     let savedHex = String(data: savedHexData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
     savedHex.count == 64 {
      backupOK = (mgSHA256Hex(data).caseInsensitiveCompare(savedHex) == .orderedSame)
  } else {
      backupOK = true   // ← SHA 文件不存在或格式不对时，直接算通过
  }
  ```
  SHA 文件被删、或备份是旧版没写 SHA 时，`backupOK` 照样是 true，界面“原厂备份”行显示“已有（校验通过）”。这行字的含义是“备份没被改过”，缺 SHA 时这个保证不存在。
- 修复方向：SHA 文件缺失或格式不对时 `backupOK = false`，并在界面文案上区分“已有（未校验）”和“已有（校验通过）”。

### F7. “恢复原值”在没有原厂备份时实际是删除键，按钮却不按备份存在与否门控

- 位置：`MobileGestalt.swift:589-626`，`restoreKey()`
- 证据：`restoreKey()` 开头只检查 `access == .readWrite` 和黑名单，不检查 `backupExists`；`let original = originalValue(forKey: key)` 在没有备份时是 nil，随后走 `extra.removeObject(forKey: key)`——把键从 CacheExtra 里删掉。按钮文案是“恢复原值”，确认框里原值显示“（不存在 / 已移除）”，不仔细看会以为是恢复，实际是删除。
- 修复方向：“恢复原值”按钮加 `store.backupExists` 门控；或把无备份时的操作明确改成“删除该键”并换文案。

---

## 三、隐患（18 条）

### H1. 传感器单例启动有竞态：两线程同时读到未启动会重复启动，停止与启动可能交错

- 位置：`DeviceInfo+SensorsMedia.swift:319-336`（`dx4NoteRead()`）、`:398-419`（`dx4ScheduleStop()` / `dx4StopIfIdle()`）
- 证据：`dx4NoteRead()` 在锁内只读 `isRunning`，`dx4StartUpdates()` 在锁外调用；两线程同时进入都会看到 `isRunning == false`，各建一个 `OperationQueue`、各调一次 `start*Updates`，回调重复写同一份缓存。`dx4StopIfIdle()` 同样在锁外调 `dx4StopUpdates()`，启动与停止一旦交错，可能出现 `isRunning == true` 但传感器已被停掉、缓存值变旧。
- 修复方向：启动/停止全过程持同一把锁，或用串行队列串行化启动与停止。

### H2. 2 秒定时器切到“配置”页后仍在跑，传感器因此永远进不了 5 秒闲置停表

- 位置：`ContentView.swift:147-164`（`liveRefreshTask` 的创建与循环）、`:165-167`（`deinit` 才取消）
- 证据：定时 Task 在 `SystemInfoViewModel.init()` 里创建，只在 `deinit` 取消；`TabView` 切页不会销毁 `InfoTabView` 的 `@StateObject`，定时器伴随 App 整个生命周期。`dx4SensorMonitor` 的 5 秒闲置停表依赖“5 秒没人读”，但定时器每 2 秒读一次传感器，停表条件永远不成立——CoreMotion 只要 App 开着就一直在采，费电且持续采运动数据。
- 修复方向：切到“配置”页或 App 进后台时暂停定时器（或用 `scenePhase` 控制启停）。

### H3. MobileGestalt 两次异步写可能交错读-改-写同一系统文件

- 位置：`MobileGestalt.swift:515`（`setValue`）、`:589`（`restoreKey`）、`:634`（`restoreAllFromBackup`）
- 证据：`isBusy` 只禁了 UI 按钮（`MGKeyDetailView` 里 `.disabled(store.isBusy)`），没有串行化写操作本身；两次写如果在前一次的 `Task.detached` 完成前又发起，后一次读到的可能是前一次写一半的文件，或直接覆盖前一次的修改。
- 修复方向：写操作加一把串行锁/Actor 串行化，或在 `setValue` 入口处判断 `isBusy` 直接拒绝第二次调用。

### H4. 已安装 App 为取前 20 个，先对每个 App 的整个 bundle 做文件枚举算大小

- 位置：`DeviceInfo+InstalledApps.swift:99`、`177`（每个 App 都调 `dx5AppSize`）、`:186-224`（`dx5AppSize` 全目录枚举）、`:228`（排序后才取前 20）
- 证据：`dx5AppsFromLSApplicationWorkspace()` 和 `dx5AppFromBundleDirectory()` 里每个 App 都立即算大小，`dx5BuildInstalledAppsSection()` 排完序才取前 20。沙盒下读不到目录、立刻返回 nil，所以 Suzuki 真机上加载很快；但在越狱可读的环境里，几百个 App × 每个 bundle 几千个文件，全量枚举一次可能拖几秒到几十秒，且每次下拉刷新都重算，首次加载会被它拖住。
- 修复方向：先取 bundle 列表、只对排序候选算大小，或把大小计算改成懒加载/后台分批。

### H5. `collectAll()` 在后台线程调 UIKit（`UIScreen.main`、`UIDevice`、`UITextInputMode.activeInputModes`）

- 位置：`DeviceInfo.swift:50-104`（`collectAll` 经 `Task.detached` 在后台线程跑）；`DeviceInfo+DeviceExtras.swift:128-145`（`systemSection()`）
- 证据：`refresh()` 用 `Task.detached` 调 `collectAll()`，里面一路调 `UIScreen.main`、`UIDevice.current`、`UITextInputMode.activeInputModes`。实测 iOS 27.0.1 上没崩（第二次崩溃日志里 `systemSection()` 的 `activeInputModes` 链路走完了才到 TCC 杀进程那一步），但 UIKit 的主线程规则没保证，`activeInputModes` 还会触发键盘扩展加载，属于版本相关的潜在风险。
- 修复方向：UIKit 调用收敛到主线程取，或至少把 `activeInputModes` 移到主线程执行。

### H6. 每次全量刷新 `InfoItem` 都换全新 UUID，List 每次下拉刷新全行重建

- 位置：`DeviceInfo.swift:12-16`（`struct InfoItem: Identifiable { let id = UUID() ... }`）；`ContentView.swift:180-190`（`refresh()` 整体替换 `sections`）
- 证据：`id` 是每次 `init` 现生成的 UUID，全量刷新后所有行的 id 全变，SwiftUI diff 认为全是新行，全部重建；行内状态（如有）会丢，滚动位置只能靠 List 自身维持。
- 修复方向：`InfoItem.id` 改成按 `label`（组内唯一）生成，或用 `label` 作标识。

### H7. 首次加载最长阻塞约 2.2 秒，期间列表全空、无加载提示

- 位置：`DeviceInfo.swift:50-55`（`collectAll()` 先采 CPU 基线、睡 0.2 秒）；`DeviceInfo.swift:NetworkMonitor.currentType()`（首次最多等 2 秒）
- 证据：`collectAll()` 开头 `_ = cpuUsage()` + `Thread.sleep(0.2)`，`networkSection()` 里 `currentType()` 首次最多等 2 秒信号量；`.task { await viewModel.refresh() }` 完成前 `sections` 是空数组，界面只有开关卡片、列表区全空。
- 修复方向：先显示静态值、动态值随后补，或加一个加载中占位。

### H8. “实时刷新”开关无障碍标签，VoiceOver 只读到“开关”

- 位置：`ContentView.swift:70-73`
- 证据：`Toggle("", isOn: $viewModel.liveRefreshEnabled).labelsHidden()`，旁边是独立的 `Text("实时刷新")`；`labelsHidden()` 隐藏的是视觉标签，VoiceOver 下开关本身没有可读名称。
- 修复方向：给 Toggle 加 `.accessibilityLabel("实时刷新")`。

### H9. 版本号仍是 1.3：运动权限、分辨率、启动屏、图标、显示名、开关布局 6 处改动后未升版

- 位置：`Info.plist`（`CFBundleShortVersionString` 1.3、`CFBundleVersion` 1）；`SystemInfo.xcodeproj/project.pbxproj`（`MARKETING_VERSION = 1.3`、`CURRENT_PROJECT_VERSION = 1`）
- 证据：1.3 之后已落地的改动——补 `NSMotionUsageDescription` / `NSBluetoothAlwaysUsageDescription`、补 `UILaunchScreen`、分辨率改读 `nativeBounds`、换 AppIcon、加 `CFBundleDisplayName`、开关移出 List——版本号一处没动。按 Suzuki“每次发有改动的新构建都要更新版本号”的规则，下一版应升版（具体升到哪个号由他定）。
- 修复方向：发版时升版并同步改四处（Info.plist 两处 + 工程两处）。

### H10. `AppIcon.appiconset` 里多了一个图片生成工具的 JSON 元数据文件

- 位置：`SystemInfo/Assets.xcassets/AppIcon.appiconset/media-generation-systeminfo-appicon-1024-1795957498.json`（未进 git，`git status` 显示 `??`）
- 证据：该文件不在 `Contents.json` 的 `images` 列表里，`actool` 构建时会忽略，不影响包；但它是不应进仓库的杂物。
- 修复方向：删掉该文件（或加进 `.gitignore`）。

### H11. `UIRequiredDeviceCapabilities` 仍写 `armv7`（32 位老能力）

- 位置：`Info.plist`
- 证据：`UIRequiredDeviceCapabilities` 只有 `armv7`。iOS 11 起的设备全是 arm64，这个键对现在机型无意义，属于陈旧配置（无害，但该清）。
- 修复方向：删掉该键或改成 `arm64`。

### H12. 注释写错：“CoreMotion 不需要用户授权弹窗，不用处理权限”——事实相反

- 位置：`DeviceInfo+SensorsMedia.swift:236-238`，`dx4SensorMonitor` 类注释
- 证据：注释原文是“CoreMotion 不需要用户授权弹窗，不用处理权限”。事实是读 CoreMotion 必须配 `NSMotionUsageDescription`，缺了会被 TCC 直接杀进程——2026-11-29 20:36 的真机日志（`SystemInfo-2026-11-29-203615.ips`，TCC 命名空间 SIGABRT）就是这么崩的。键现在已补上，但注释会误导后人删掉该键。
- 修复方向：把注释改成“CoreMotion 需要 NSMotionUsageDescription，缺了会被系统杀进程”。

### H13. 删了原厂备份后、未重启前又改键，新备份会以已被改过的文件为“原厂”

- 位置：`MobileGestalt.swift:515`（`setValue` 步骤 1，备份只在 `!fileExists(backupURL)` 时创建）
- 证据：`setValue()` 里“没有备份就先备份当前系统文件”。“重建系统纯净缓存”会归档并删除备份；若用户删完备份、在重启（系统重建原厂缓存）之前又改了一个键，`setValue` 会把当前已被改过的文件存为新的“原厂备份”，原厂基准被污染，之后“恢复全部原厂备份”恢复的是改过的值。
- 修复方向：创建备份前校验当前文件是否为原厂状态（或在重建纯净缓存后、重启完成前禁用写操作）。

### H14. `restoreAllFromBackup` 的系统版本交叉核对可能静默跳过

- 位置：`MobileGestalt.swift:652-653`
- 证据：
  ```swift
  let backupBuild = backupDict["CacheVersion"] as? String ?? ""
  let liveBuild = liveDict["CacheVersion"] as? String ?? ""
  ```
  `CacheVersion` 只按 `String` 取；文件里若是数字类型，取不到就变成空字符串，`!backupBuild.isEmpty && !liveBuild.isEmpty` 的条件不成立，版本比对直接跳过（UUID、CacheData 长度、机型三项仍在比对）。四项交叉核对的说法有一项可能没在工作。
- 修复方向：`CacheVersion` 同时兼容 `String` 与 `NSNumber`（转字符串再比对）。

### H15. 充电功率在电流为负时可能显示负瓦数

- 位置：`DeviceInfo+DeviceExtras.swift`，`dx1ChargingPowerText()`
- 证据：只检查了 `batteryState == .charging`，没检查 `InstantAmperage >= 0`；充电瞬间电流读数若为负，会显示“-0.5 W”之类。
- 修复方向：电流或电压为负时返回“不可用”。

### H16. `machineIdentifier()` 第二次 `sysctlbyname` 不检查返回值，失败时型号行显示空白

- 位置：`DeviceInfo.swift:146-152`
- 证据：
  ```swift
  var size = 0
  sysctlbyname("hw.machine", nil, &size, nil, 0)
  guard size > 0 else { return "不可用" }
  var machine = [CChar](repeating: 0, count: size)
  sysctlbyname("hw.machine", &machine, &size, nil, 0)   // ← 返回值没检查
  return String(cString: machine)
  ```
  第二次调用失败时 `machine` 全是 0，`String(cString:)` 返回 `""`，设备分组“型号”行显示空白。同文件 `MobileGestalt.swift` 的 `mgMachineIdentifier()` 做了 `guard ... == 0 else { return "" }`，两处写法不一致。
- 修复方向：第二次调用也检查返回值，失败返回“不可用”。

### H17. `safeAreaInset` 的 96pt 是估算值，未按真机底栏高度实测；iOS 16–17 下多出死空白

- 位置：`ContentView.swift:107-109`
- 证据：`Color.clear.frame(height: 96)`。iOS 26 悬浮底栏约 64pt + 底部安全区（iPhone 17 Pro Max 上 34pt）≈ 98pt，96pt 可能差 2pt，最后一行仍可能被底栏盖住一点；底栏随 `.tabBarMinimizeBehavior(.onScrollDown)` 收起后，96pt 空白还留在底部；iOS 16–17 是非悬浮标准底栏，List 本身已按安全区避开底栏，再加 96pt 就是纯死空白。
- 修复方向：按系统版本区分——只在 iOS 26+ 加该 inset（或用量到的实际底栏高度计算）。

### H18. iOS 16–25 下“实时刷新”玻璃卡片没有任何背景，看上去像一行悬空的文字+开关

- 位置：`GlassStyle.swift`（`applyGlassCard()` 低版本原样返回）；`ContentView.swift:65-80`
- 证据：`applyGlassCard()` 在 iOS 26 以下直接返回 `self`，不加任何背景或边框；卡片与下面的列表之间只有 8pt 间距，没有视觉分隔。
- 修复方向：低版本给卡片加一个系统灰背景（`Color(.secondarySystemGroupedBackground)` 之类）或描边。

---

## 四、本次新改动确认（3 处，均已在源码里）

1. **“实时刷新”开关移出 List、改成列表上方单独玻璃卡片**——`ContentView.swift:65-80`：`HStack`（`Text("实时刷新")` + `Spacer()` + `Toggle(...).labelsHidden()`）+ `.applyGlassCard()`，在 `List` 外面的 `VStack` 里；`.refreshable` 在 `List` 上（`:102`）；`List` 底部加了 `.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 96) }`（`:107-109`）。截图里的错位（分隔线透过玻璃划过文字）根因已消除（96pt 估算值的问题见隐患 H17）。
2. **`CFBundleDisplayName = 系统信息`**——`Info.plist` 已有该键，值为“系统信息”。
3. **AppIcon 换成新生成的芯片图标**——`Assets.xcassets/AppIcon.appiconset/` 9 个 PNG 全部已替换，实测像素尺寸与 `Contents.json` 声明一致（1024、40、60、58、87、80、120、120、180），1024 图实测为 RGB 无 alpha（colortype 2），图标内容为深蓝紫玻璃底上的芯片+电路纹（已看图确认）；`git status` 显示 9 个文件均为已修改未提交状态。

---

## 五、已确认修好的旧 bug（4 条，逐项核对源码）

| 旧 bug | 确认结果 |
|---|---|
| IOKit 电池字典二次释放 | 已修好。`DeviceInfo+DeviceExtras.swift:222`：`matching.takeUnretainedValue()`；`:235`：属性字典 `takeRetainedValue()`；服务用 `defer { releaseFn(service) }` 释放。所有权规则与注释一致，无二次释放路径 |
| 缺 `NSMotionUsageDescription` / `NSBluetoothAlwaysUsageDescription` | 已修好。`Info.plist` 里两键都在，文案齐全 |
| 缺 `UILaunchScreen` 致兼容模式、分辨率用 `bounds × scale` 算错 | 已修好。`Info.plist` 有 `UILaunchScreen`（空 dict）；`DeviceInfo.swift` 屏幕分组已改读 `nativeBounds`（真机像素），注释写明了原因 |
| `uptimeText` / `networkSpeedText` 未定义、“运营商”重复行 | 已修好。`DeviceInfo.swift` 里 `uptimeText()`、`networkSpeedText()` 均已定义；`networkSection()` 里只有一处“运营商”注释说明由 `extraNetworkItems` 提供，无重复 |

---

## 六、数据准确性抽查（不是 bug，列出来备查）

- 机型对照表抽查：iPhone 12 Pro Max 458 PPI、iPhone 13 Pro Max 458、iPhone 14/15/16/17 Pro Max 460、iPhone 12 mini / 13 mini 476，均与公开规格一致；截图上的 iPhone 17 Pro Max（iPhone18,2、A19 Pro、2025-09-19、iOS 26 – 仍在支持、6 核）与表内数据一致。
- iPhone 18 全系（iPhone19,2 / 19,3 / 19,7 / 19,4）与 iPhone 17e（iPhone18,5）的 2026 年日期、A20 Pro 等数据来自 kudit/Device 开源库，无法验证真伪，原样沿用，已在之前告知过用户，不再重复报。
- “不可用”回落抽查：CPU 频率/温度、蜂窝信号强度、环境光、静音状态、文件系统类型、已连接设备数均直接返回“不可用”，没有编假数据；内存压力明确标“（估算）”；电池健康度是 Max/Design 实算值。

---

## 七、最严重的 5 条（按影响排序）

1. **C1**——已安装 App 的 `perform()` 无 `respondsToSelector` 保护，私有 selector 一改就崩（唯一会崩项）。
2. **F1**——蓝牙开关状态首次必显示“不可用”且永不自动更新（用户可见的功能错）。
3. **H4**——已安装 App 全量枚举算大小，越狱可读时首次加载可能拖几秒到几十秒（性能）。
4. **F6**——原厂备份 SHA 缺失时默认算校验通过，安全保证不存在却显示“已有（校验通过）”。
5. **F2**——传感器分组首次打开 5 项全“不可用”，2 秒后才出值（用户可见，容易被当成传感器坏了）。
