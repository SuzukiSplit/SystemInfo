import Foundation
import UIKit
import Darwin

// MARK: - DeviceInfo 扩展：设备补充项 / 电池补充项 / 系统分组
//
// 只提供三个公开入口（extension DeviceInfo），其余辅助一律加 dx1 前缀、
// 定义在本文件内，不碰 DeviceInfo.swift 的任何内容。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、但能用 →“未获得数据”；
// “不可用”只留给真正没有这项能力/接口的情况。绝不崩溃、绝不编假数据。
// 只用 iOS 16 能用的 API，不用 iOS 17+ 的 API。

// MARK: - IOKit 私有接口的 C 函数类型（dlopen + dlsym 动态解析，不直接链接 IOKit）

private typealias dx1IOServiceMatchingFn = @convention(c) (UnsafePointer<CChar>) -> Unmanaged<CFDictionary>?
private typealias dx1IOServiceGetMatchingServiceFn = @convention(c) (UInt32, CFDictionary) -> UInt32
private typealias dx1IORegistryEntryCreateCFPropertiesFn = @convention(c) (UInt32, UnsafeMutablePointer<Unmanaged<CFDictionary>?>, CFAllocator?, UInt32) -> Int32
private typealias dx1IOObjectReleaseFn = @convention(c) (UInt32) -> Int32

extension DeviceInfo {

    // MARK: - 1. 设备补充项（追加到现有“设备”分组末尾，6 项）

    static func extraDeviceItems() -> [InfoItem] {
        return [
            InfoItem(label: "序列号", value: dx1MGString(forKey: "SerialNumber")),
            InfoItem(label: "UDID", value: dx1MGString(forKey: "UniqueDeviceID")),
            InfoItem(label: "IMEI", value: dx1MGString(forKey: "InternationalMobileEquipmentIdentity")),
            InfoItem(label: "越狱状态", value: dx1JailbreakStatus()),
            InfoItem(label: "容量版本", value: dx1CapacityVersionText()),
            InfoItem(label: "设备颜色", value: dx1MGValueString(forKey: "DeviceColor"))
        ]
    }

    // MARK: - 2. 电池补充项（追加到现有“电池”分组末尾，11 项）

    static func extraBatteryItems() -> [InfoItem] {
        let props = dx1SmartBatteryProperties()
        // HID 快照（带 2 秒缓存）：充电器输入功率/电压/电流 + 电池温度中位数。
        // HID 读不到时 hid 是 .empty，相关项显示“未获得数据”，不影响原有 8 项。
        let hid = DeviceInfo.dx6HIDSnapshot()

        let maxCapacity = props.flatMap { dx1BatteryInt($0, "MaxCapacity") }
        let designCapacity = props.flatMap { dx1BatteryInt($0, "DesignCapacity") }
        let cycleCount = props.flatMap { dx1BatteryInt($0, "CycleCount") }
        let temperatureRaw = props.flatMap { dx1BatteryInt($0, "Temperature") }
        let voltageRaw = props.flatMap { dx1BatteryInt($0, "Voltage") }
        let amperageRaw = props.flatMap { dx1BatteryInt($0, "InstantAmperage") }

        // 电池容量（mAh）
        let maxCapacityText: String
        if let maxCapacity {
            maxCapacityText = "\(maxCapacity) mAh"
        } else {
            maxCapacityText = "未获得数据"
        }

        // 设计容量（mAh）
        let designCapacityText: String
        if let designCapacity {
            designCapacityText = "\(designCapacity) mAh"
        } else {
            designCapacityText = "未获得数据"
        }

        // 循环次数
        let cycleCountText: String
        if let cycleCount {
            cycleCountText = "\(cycleCount) 次"
        } else {
            cycleCountText = "未获得数据"
        }

        // 电池温度：HID 的 TG0B/TG0C/TG0H/TG0V 4 个全读到时取中位数
        //（TG0B 充电时偏高，取最大值会虚高）；读不全就退回注册表单点原始值。
        let temperatureText: String
        if let median = hid.batteryTempMedian {
            temperatureText = String(format: "%.1f°C", locale: Locale(identifier: "en_US_POSIX"), median)
        } else if let temperatureRaw {
            temperatureText = String(format: "%.1f°C", locale: Locale(identifier: "en_US_POSIX"), Double(temperatureRaw) / 100.0)
        } else {
            temperatureText = "未获得数据"
        }

        // 充电/放电功率：充电时显示充电瓦数，不充电时显示耗电瓦数
        let powerItem = dx1PowerItem(props: props)

        // 电池电压（mV → V，两位小数）/ 电池电流（mA → A，两位小数，
        // 充电为正、放电为负）：与 extraBatteryDynamicValues() 的格式、
        // label 一字不差（V2-F2 方案 A）。
        let voltageText = voltageRaw.map { String(format: "%.2f V", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 1000.0) } ?? "未获得数据"
        let currentText = amperageRaw.map { String(format: "%.2f A", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 1000.0) } ?? "未获得数据"

        // 电池健康度：MaxCapacity / DesignCapacity × 100，钳制到 100%
        //（新电池 Max > Design 时不显示 103%，详情页容量条不溢出）。
        let healthText: String
        if let maxCapacity, let designCapacity, designCapacity > 0 {
            let healthPercent = min(Double(maxCapacity) / Double(designCapacity) * 100.0, 100.0)
            healthText = String(format: "%.0f%%", locale: Locale(identifier: "en_US_POSIX"), healthPercent)
        } else {
            healthText = "未获得数据"
        }

        // 充电器输入功率/电压/电流（HID VQ0u × IQ0u）：与动态值 label 一字不差。
        // 无线充电没有输入电流传感器，输入功率显示“未获得数据”（电源标签里
        // 按任务要求显示“—”并注原因）；HID 读不到时三项都是“未获得数据”。
        let chargerInputPowerText = hid.inputWatts.map { String(format: "%.1f W", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据"
        let chargerInputVoltageText = hid.inputVolts.map { String(format: "%.2f V", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据"
        let chargerInputCurrentText = hid.inputAmps.map { String(format: "%.2f A", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据"

        return [
            InfoItem(label: "电池容量", value: maxCapacityText),
            InfoItem(label: "设计容量", value: designCapacityText),
            InfoItem(label: "循环次数", value: cycleCountText),
            InfoItem(label: "电池温度", value: temperatureText),
            InfoItem(label: powerItem.label, value: powerItem.value),
            InfoItem(label: "电池健康度", value: healthText),
            InfoItem(label: "电池电压", value: voltageText),
            InfoItem(label: "电池电流", value: currentText),
            InfoItem(label: "充电器输入功率", value: chargerInputPowerText),
            InfoItem(label: "充电器输入电压", value: chargerInputVoltageText),
            InfoItem(label: "充电器输入电流", value: chargerInputCurrentText)
        ]
    }

    // MARK: - 3. 系统分组（新建分组，标题“系统”，8 项）

    static func systemSection() -> InfoSection {
        // 键盘语言：全部激活输入法的 language，用“、”拼起来。
        // UITextInputMode.activeInputModes 必须在主线程调（H5：还会触发键盘扩展加载），
        // collectAll 在后台线程跑，这里用 mainSync 跳到主线程取。
        let keyboardLanguages = mainSync {
            UITextInputMode.activeInputModes
                .compactMap { $0.primaryLanguage }
                .filter { !$0.isEmpty }
        }
        let keyboardLanguageText = keyboardLanguages.isEmpty
            ? "未获得数据"
            : keyboardLanguages.joined(separator: "、")

        // 无障碍三项也必须在主线程读（V2-H1：systemSection 在 collectAll 后台线程跑）。
        let (voiceOver, boldText, reduceMotion) = mainSync {
            (UIAccessibility.isVoiceOverRunning, UIAccessibility.isBoldTextEnabled, UIAccessibility.isReduceMotionEnabled)
        }

        return InfoSection(title: "系统", items: [
            InfoItem(label: "时区", value: TimeZone.current.identifier),
            InfoItem(label: "语言", value: Locale.preferredLanguages.first ?? "未获得数据"),
            InfoItem(label: "地区", value: Locale.current.regionCode ?? "未获得数据"),
            InfoItem(label: "键盘语言", value: keyboardLanguageText),
            InfoItem(label: "系统启动时间", value: dx1BootDateText()),
            InfoItem(label: "旁白 VoiceOver", value: voiceOver ? "开" : "关"),
            InfoItem(label: "粗体文字", value: boldText ? "开" : "关"),
            InfoItem(label: "减弱动态效果", value: reduceMotion ? "开" : "关")
        ])
    }

    // MARK: - dx1 辅助函数（全部定义在本文件，不用 DeviceInfo.swift 的 private 辅助）

    // MARK: - MGCopyAnswer 实时查询（只读）
    //
    // 从 /usr/lib/libMobileGestalt.dylib 里动态解析 MGCopyAnswer，
    // 遵循 CoreFoundation 的 +1 Copy 规则（takeRetainedValue 交给 ARC）。
    // 只读序列号 / UDID / IMEI / 设备颜色，不写系统缓存，不依赖已删的
    // MobileGestalt.swift（Erosion-CN 配置页）。

    private typealias MGCopyAnswerFn = @convention(c) (CFString) -> Unmanaged<CFTypeRef>?

    private static let mgCopyAnswerFn: MGCopyAnswerFn? = {
        let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY | RTLD_LOCAL)
        guard let sym = dlsym(handle ?? UnsafeMutableRawPointer(bitPattern: -2), "MGCopyAnswer") else {
            return nil
        }
        return unsafeBitCast(sym, to: MGCopyAnswerFn.self)
    }()

    /// 实时查询一个键的当前值（系统实际返回的值）。查不到返回 nil。
    private static func mgQueryLiveRaw(forKey key: String) -> Any? {
        #if os(iOS) && !targetEnvironment(simulator)
        guard let fn = mgCopyAnswerFn, !key.isEmpty else { return nil }
        return fn(key as CFString)?.takeRetainedValue()
        #else
        return nil
        #endif
    }

    /// MobileGestalt 键值取字符串：是字符串且非空才显示，否则“未获得数据”。
    private static func dx1MGString(forKey key: String) -> String {
        guard let raw = mgQueryLiveRaw(forKey: key),
              let text = raw as? String,
              !text.isEmpty else {
            return "未获得数据"
        }
        return text
    }

    /// MobileGestalt 键值取原值显示：字符串直接显示；非字符串但有值时
    /// 用 String(describing:) 显示原值；无值或空字符串 →“未获得数据”。
    /// （“设备颜色”用这个；序列号 / UDID / IMEI 用上面的 dx1MGString。）
    private static func dx1MGValueString(forKey key: String) -> String {
        guard let raw = mgQueryLiveRaw(forKey: key) else {
            return "未获得数据"
        }
        if let text = raw as? String {
            return text.isEmpty ? "未获得数据" : text
        }
        return String(describing: raw)
    }

    /// 越狱状态：任一越狱痕迹路径存在 →“已越狱”；
    /// 都不存在时，用能否读出 /var/mobile 判断本次检查本身是否有效：
    /// 能读出 → 检查有效 →“未越狱”；读不出（沙盒挡住）→“未知（沙盒内无法确认）”。
    private static func dx1JailbreakStatus() -> String {
        let jailbreakPaths = [
            "/Applications/Cydia.app",
            "/var/lib/dpkg",
            "/var/lib/apt",
            "/usr/bin/sshd",
            "/var/jb",
            "/private/var/lib/apt"
        ]
        let fileManager = FileManager.default
        if jailbreakPaths.contains(where: { fileManager.fileExists(atPath: $0) }) {
            return "已越狱"
        }
        if (try? fileManager.contentsOfDirectory(atPath: "/var/mobile")) != nil {
            return "未越狱"
        }
        return "未知（沙盒内无法确认）"
    }

    /// 容量版本：根目录 volumeTotalCapacityKey 总量（十进制 GB）取最近的
    /// 标准容量（64 / 128 / 256 / 512 / 1024 / 2048 / 4096），显示如“256 GB”；
    /// 最近档相对误差超过约 20%（总量离任何标准档都太远）→“未获得数据”，
    /// 不硬归到某一档；读不到 →“未获得数据”。
    private static func dx1CapacityVersionText() -> String {
        let rootURL = URL(fileURLWithPath: "/")
        guard let values = try? rootURL.resourceValues(forKeys: [.volumeTotalCapacityKey]),
              let total = values.volumeTotalCapacity,
              total > 0 else {
            return "未获得数据"
        }
        let totalGB = Double(total) / 1_000_000_000.0
        let standards: [Double] = [64, 128, 256, 512, 1024, 2048, 4096]
        guard let nearest = standards.min(by: { abs($0 - totalGB) < abs($1 - totalGB) }),
              abs(nearest - totalGB) / nearest <= 0.2 else {
            return "未获得数据"
        }
        return "\(Int(nearest)) GB"
    }

    // MARK: - IOKit 句柄与函数指针（static let，只 dlopen/dlsym 一次）
    //
    // 照同一文件里 mgCopyAnswerFn 的样子：只解析一次，不每次调用都
    // dlopen（V2-H4）。句柄永不 dlclose——函数指针在进程生命周期内
    // 一直有效，dlclose 后指针失效反而危险；dlopen 同一路径只增加
    // 一次引用计数，不再每 2 秒 +1。

    private static let dx1IOKitHandle: UnsafeMutableRawPointer? = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL)

    private static let dx1IOServiceMatchingFnValue: dx1IOServiceMatchingFn? = {
        guard let handle = dx1IOKitHandle,
              let sym = dlsym(handle, "IOServiceMatching") else { return nil }
        return unsafeBitCast(sym, to: dx1IOServiceMatchingFn.self)
    }()

    private static let dx1IOServiceGetMatchingServiceFnValue: dx1IOServiceGetMatchingServiceFn? = {
        guard let handle = dx1IOKitHandle,
              let sym = dlsym(handle, "IOServiceGetMatchingService") else { return nil }
        return unsafeBitCast(sym, to: dx1IOServiceGetMatchingServiceFn.self)
    }()

    private static let dx1IORegistryEntryCreateCFPropertiesFnValue: dx1IORegistryEntryCreateCFPropertiesFn? = {
        guard let handle = dx1IOKitHandle,
              let sym = dlsym(handle, "IORegistryEntryCreateCFProperties") else { return nil }
        return unsafeBitCast(sym, to: dx1IORegistryEntryCreateCFPropertiesFn.self)
    }()

    private static let dx1IOObjectReleaseFnValue: dx1IOObjectReleaseFn? = {
        guard let handle = dx1IOKitHandle,
              let sym = dlsym(handle, "IOObjectRelease") else { return nil }
        return unsafeBitCast(sym, to: dx1IOObjectReleaseFn.self)
    }()

    /// IOKit 查 AppleSmartBattery 的属性字典。
    /// 任何一步失败（dlopen 失败、符号找不到、服务找不到、属性取不到）
    /// 都返回 nil，调用方把对应项显示为“未获得数据”，绝不崩溃。
    /// 注意：不直接链接 IOKit，全程 dlopen + dlsym；用完的服务一定
    /// IOObjectRelease；属性字典按 CoreFoundation +1 Copy 规则
    /// takeRetainedValue 交给 ARC；matching 字典例外——它会被
    /// IOServiceGetMatchingService 消耗，只能 takeUnretainedValue，
    /// 否则 ARC 二次释放会崩（2026-11-29 真机已崩过一次）；
    /// 不用已废弃的 kIOMasterPortDefault，
    /// kIOMainPortDefault 在 iOS 上就是 0，这里直接用 0。
    private static func dx1SmartBatteryProperties() -> [String: Any]? {
        guard let matchingFn = dx1IOServiceMatchingFnValue,
              let getServiceFn = dx1IOServiceGetMatchingServiceFnValue,
              let createPropsFn = dx1IORegistryEntryCreateCFPropertiesFnValue,
              let releaseFn = dx1IOObjectReleaseFnValue else {
            return nil
        }

        // kIOMainPortDefault == 0
        let mainPort: UInt32 = 0
        let matching: Unmanaged<CFDictionary>? = "AppleSmartBattery".withCString { matchingFn($0) }
        guard let matching else {
            return nil
        }
        // IOServiceGetMatchingService 会接管（消耗）matching 字典，所以这里
        // 绝不能用 takeRetainedValue 交给 ARC——ARC 会在函数结束时再释放
        // 一次，IOKit 已经释放过一次了，二次释放就是野指针崩溃
        // （2026-11-29 真机日志：启动 0.36 秒后在 objc_release 里崩，
        // 崩的就是这一行交出去的字典）。用 takeUnretainedValue 只拿指针，
        // 所有权直接交给 IOServiceGetMatchingService 消耗。
        let matchingDict = matching.takeUnretainedValue()
        let service = getServiceFn(mainPort, matchingDict)
        guard service != 0 else {
            return nil
        }
        defer { _ = releaseFn(service) }

        var props: Unmanaged<CFDictionary>? = nil
        // KERN_SUCCESS == 0
        let result = createPropsFn(service, &props, kCFAllocatorDefault, 0)
        guard result == 0, let retainedProps = props else {
            return nil
        }
        let dict = retainedProps.takeRetainedValue() as NSDictionary
        return dict as? [String: Any]
    }

    /// 充电/放电功率标签：充电中/已充满 →“充电功率”，其余 →“放电功率”。
    /// 读不到 props 时也按 batteryState 给标签，不再默认“充电功率”（V2-F3）。
    private static func dx1PowerLabel(for state: UIDevice.BatteryState) -> String {
        if state == .charging || state == .full {
            return "充电功率"
        }
        return "放电功率"
    }

    /// 充电/放电功率：电流(mA) × 电压(mV) / 1e6 = 瓦。
    /// 充电时（充电中/已充满）标签“充电功率”；不充电时标签“放电功率”，
    /// 用电流绝对值算耗电功率；电流或电压任一拿不到、电压 <= 0 或
    /// 电流 == 0 时，按 batteryState 给标签、值“未获得数据”（V2-F3/V2-H6）。
    /// 不充电时 InstantAmperage 是负数（放电电流），取绝对值。
    /// 注意：这里只读 batteryState，不设 isBatteryMonitoringEnabled——
    /// 那个开关只在 App 启动时（SystemInfoApp.init，主线程）设一次。
    private static func dx1PowerItem(props: [String: Any]?) -> (label: String, value: String) {
        // batteryState 也必须在主线程读（V2-H1），一次取好下面两次共用。
        let batteryState = mainSync { UIDevice.current.batteryState }
        guard let amperage = props.flatMap({ dx1BatteryInt($0, "InstantAmperage") }),
              let voltage = props.flatMap({ dx1BatteryInt($0, "Voltage") }),
              voltage > 0, amperage != 0 else {
            return (dx1PowerLabel(for: batteryState), "未获得数据")
        }
        let watts = abs(Double(amperage)) * Double(voltage) / 1_000_000.0
        let value = String(format: "%.1f W", locale: Locale(identifier: "en_US_POSIX"), watts)
        return (dx1PowerLabel(for: batteryState), value)
    }

    /// 供 2 秒动态刷新用的充电/放电功率（标签会随插拔在“充电功率/放电功率”间切换）。
    /// 已并入下面的 extraBatteryDynamicValues()（整组电池补充项一起刷），
    /// 这里不再单独提供，避免同一次刷新调两次 IOKit。

    /// 电池补充项动态值（2 秒定时刷新用，F3）：容量 / 设计容量 / 循环次数 /
    /// 温度 / 充放电功率 / 健康度 / 电压 / 电流 / 充电器输入功率 / 充电器输入电压 /
    /// 充电器输入电流，全部参与动态刷新，不再只停在首次打开那一刻。
    /// 与 extraBatteryItems() 用完全相同的读取逻辑现算，label 与静态项一字不差
    ///（充放电功率的 label 会随插拔切换，刷新合并逻辑在 ContentView 里已处理）。
    /// 电压（mV → V，两位小数）和电流（mA → A，两位小数，充电为正、放电为负）
    /// 是同一趟 dx1SmartBatteryProperties() 里取的，不多调一次 IOKit。
    /// IOKit 读不到时整组返回“未获得数据”，下一次刷新再试。
    /// HID 快照带 2 秒缓存：这里读一次，主列表、电源、温度、充电器各处
    /// 同一窗口内共用，不重复做 HID I/O。
    static func extraBatteryDynamicValues() -> [DynamicValue] {
        let props = dx1SmartBatteryProperties()
        let hid = DeviceInfo.dx6HIDSnapshot()
        let maxCapacity = props.flatMap { dx1BatteryInt($0, "MaxCapacity") }
        let designCapacity = props.flatMap { dx1BatteryInt($0, "DesignCapacity") }
        let cycleCount = props.flatMap { dx1BatteryInt($0, "CycleCount") }
        let temperatureRaw = props.flatMap { dx1BatteryInt($0, "Temperature") }
        let voltageRaw = props.flatMap { dx1BatteryInt($0, "Voltage") }
        let amperageRaw = props.flatMap { dx1BatteryInt($0, "InstantAmperage") }
        let powerItem = dx1PowerItem(props: props)

        let maxCapacityText = maxCapacity.map { "\($0) mAh" } ?? "未获得数据"
        let designCapacityText = designCapacity.map { "\($0) mAh" } ?? "未获得数据"
        let cycleCountText = cycleCount.map { "\($0) 次" } ?? "未获得数据"
        // 电池温度：HID 4 键中位数优先（同 extraBatteryItems），读不全退回注册表单点。
        let temperatureText: String
        if let median = hid.batteryTempMedian {
            temperatureText = String(format: "%.1f°C", locale: Locale(identifier: "en_US_POSIX"), median)
        } else {
            temperatureText = temperatureRaw.map { String(format: "%.1f°C", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 100.0) } ?? "未获得数据"
        }
        let voltageText = voltageRaw.map { String(format: "%.2f V", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 1000.0) } ?? "未获得数据"
        let currentText = amperageRaw.map { String(format: "%.2f A", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 1000.0) } ?? "未获得数据"
        let healthText: String
        if let maxCapacity, let designCapacity, designCapacity > 0 {
            let healthPercent = min(Double(maxCapacity) / Double(designCapacity) * 100.0, 100.0)
            healthText = String(format: "%.0f%%", locale: Locale(identifier: "en_US_POSIX"), healthPercent)
        } else {
            healthText = "未获得数据"
        }
        let chargerInputPowerText = hid.inputWatts.map { String(format: "%.1f W", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据"
        let chargerInputVoltageText = hid.inputVolts.map { String(format: "%.2f V", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据"
        let chargerInputCurrentText = hid.inputAmps.map { String(format: "%.2f A", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据"

        return [
            DynamicValue(section: "电池", label: "电池容量", value: maxCapacityText),
            DynamicValue(section: "电池", label: "设计容量", value: designCapacityText),
            DynamicValue(section: "电池", label: "循环次数", value: cycleCountText),
            DynamicValue(section: "电池", label: "电池温度", value: temperatureText),
            DynamicValue(section: "电池", label: powerItem.label, value: powerItem.value),
            DynamicValue(section: "电池", label: "电池健康度", value: healthText),
            DynamicValue(section: "电池", label: "电池电压", value: voltageText),
            DynamicValue(section: "电池", label: "电池电流", value: currentText),
            DynamicValue(section: "电池", label: "充电器输入功率", value: chargerInputPowerText),
            DynamicValue(section: "电池", label: "充电器输入电压", value: chargerInputVoltageText),
            DynamicValue(section: "电池", label: "充电器输入电流", value: chargerInputCurrentText)
        ]
    }

    /// 从电池属性字典里取一个整数键（NSNumber / Int 都认），取不到返回 nil。
    private static func dx1BatteryInt(_ props: [String: Any], _ key: String) -> Int? {
        if let number = props[key] as? NSNumber {
            return number.intValue
        }
        if let intValue = props[key] as? Int {
            return intValue
        }
        return nil
    }

    /// HID 充电器信息的注册表兜底：AppleSmartBattery 属性里的
    /// AdapterDetails / AppleRawAdapterDetails（powerd 的
    /// IOPSCopyExternalPowerAdapterDetails 拿不到时补缺的键）。
    /// 供 DeviceInfo+HID.swift 用，internal（同模块可见）。
    static func dx6BatteryRegistryAdapterDetails() -> [String: Any]? {
        guard let props = dx1SmartBatteryProperties() else { return nil }
        return (props["AdapterDetails"] as? [String: Any])
            ?? (props["AppleRawAdapterDetails"] as? [String: Any])
    }

    /// 注册表单点电池温度（°C）：AppleSmartBattery 的 Temperature 键，
    /// 原始值单位是 0.01 °C；合 plausibility（-40…150 °C）才返回。
    /// 供温度标签用：HID 4 键中位数读不到时退回这个单点。
    static func dx6RegistryBatteryTempCelsius() -> Double? {
        guard let props = dx1SmartBatteryProperties(),
              let raw = dx1BatteryInt(props, "Temperature") else { return nil }
        let celsius = Double(raw) / 100.0
        guard (-40.0...150.0).contains(celsius) else { return nil }
        return celsius
    }

    /// 系统启动时间：开机时刻 = 现在 − systemUptime，格式 yyyy-MM-dd HH:mm:ss。
    private static func dx1BootDateText() -> String {
        let bootDate = Date(timeIntervalSinceNow: -ProcessInfo.processInfo.systemUptime)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: bootDate)
    }
}
