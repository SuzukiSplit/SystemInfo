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

    // MARK: - 2. 电池补充项（追加到现有“电池”分组末尾，6 项）

    static func extraBatteryItems() -> [InfoItem] {
        let props = dx1SmartBatteryProperties()

        let maxCapacity = props.flatMap { dx1BatteryInt($0, "MaxCapacity") }
        let designCapacity = props.flatMap { dx1BatteryInt($0, "DesignCapacity") }
        let cycleCount = props.flatMap { dx1BatteryInt($0, "CycleCount") }
        let temperatureRaw = props.flatMap { dx1BatteryInt($0, "Temperature") }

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

        // 电池温度：原始值单位是 0.01°C
        let temperatureText: String
        if let temperatureRaw {
            temperatureText = String(format: "%.1f°C", Double(temperatureRaw) / 100.0)
        } else {
            temperatureText = "未获得数据"
        }

        // 充电/放电功率：充电时显示充电瓦数，不充电时显示耗电瓦数
        let powerItem = dx1PowerItem(props: props)

        // 电池健康度：MaxCapacity / DesignCapacity × 100
        let healthText: String
        if let maxCapacity, let designCapacity, designCapacity > 0 {
            healthText = String(format: "%.0f%%", Double(maxCapacity) / Double(designCapacity) * 100.0)
        } else {
            healthText = "未获得数据"
        }

        return [
            InfoItem(label: "电池容量", value: maxCapacityText),
            InfoItem(label: "设计容量", value: designCapacityText),
            InfoItem(label: "循环次数", value: cycleCountText),
            InfoItem(label: "电池温度", value: temperatureText),
            InfoItem(label: powerItem.label, value: powerItem.value),
            InfoItem(label: "电池健康度", value: healthText)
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

        return InfoSection(title: "系统", items: [
            InfoItem(label: "时区", value: TimeZone.current.identifier),
            InfoItem(label: "语言", value: Locale.preferredLanguages.first ?? "未获得数据"),
            InfoItem(label: "地区", value: Locale.current.regionCode ?? "未获得数据"),
            InfoItem(label: "键盘语言", value: keyboardLanguageText),
            InfoItem(label: "系统启动时间", value: dx1BootDateText()),
            InfoItem(label: "旁白 VoiceOver", value: UIAccessibility.isVoiceOverRunning ? "开" : "关"),
            InfoItem(label: "粗体文字", value: UIAccessibility.isBoldTextEnabled ? "开" : "关"),
            InfoItem(label: "减弱动态效果", value: UIAccessibility.isReduceMotionEnabled ? "开" : "关")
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
    /// 标准容量（64 / 128 / 256 / 512 / 1024 / 2048），显示如“256 GB”；
    /// 读不到 →“未获得数据”。
    private static func dx1CapacityVersionText() -> String {
        let rootURL = URL(fileURLWithPath: "/")
        guard let values = try? rootURL.resourceValues(forKeys: [.volumeTotalCapacityKey]),
              let total = values.volumeTotalCapacity,
              total > 0 else {
            return "未获得数据"
        }
        let totalGB = Double(total) / 1_000_000_000.0
        let standards: [Double] = [64, 128, 256, 512, 1024, 2048]
        guard let nearest = standards.min(by: { abs($0 - totalGB) < abs($1 - totalGB) }) else {
            return "未获得数据"
        }
        return "\(Int(nearest)) GB"
    }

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
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL) else {
            return nil
        }
        guard let matchingSym = dlsym(handle, "IOServiceMatching"),
              let getServiceSym = dlsym(handle, "IOServiceGetMatchingService"),
              let createPropsSym = dlsym(handle, "IORegistryEntryCreateCFProperties"),
              let releaseSym = dlsym(handle, "IOObjectRelease") else {
            return nil
        }
        let matchingFn = unsafeBitCast(matchingSym, to: dx1IOServiceMatchingFn.self)
        let getServiceFn = unsafeBitCast(getServiceSym, to: dx1IOServiceGetMatchingServiceFn.self)
        let createPropsFn = unsafeBitCast(createPropsSym, to: dx1IORegistryEntryCreateCFPropertiesFn.self)
        let releaseFn = unsafeBitCast(releaseSym, to: dx1IOObjectReleaseFn.self)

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

    /// 充电/放电功率：电流(mA) × 电压(mV) / 1e6 = 瓦。
    /// 充电时（充电中/已充满）标签“充电功率”；不充电时标签“放电功率”，
    /// 用电流绝对值算耗电功率；电流或电压任一拿不到 → 标签保持“充电功率”、值“未获得数据”。
    /// 不充电时 InstantAmperage 是负数（放电电流），取绝对值。
    private static func dx1PowerItem(props: [String: Any]?) -> (label: String, value: String) {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        guard let amperage = props.flatMap({ dx1BatteryInt($0, "InstantAmperage") }),
              let voltage = props.flatMap({ dx1BatteryInt($0, "Voltage") }) else {
            return ("充电功率", "未获得数据")
        }
        let watts = abs(Double(amperage)) * Double(voltage) / 1_000_000.0
        let value = String(format: "%.1f W", watts)
        if device.batteryState == .charging || device.batteryState == .full {
            return ("充电功率", value)
        }
        return ("放电功率", value)
    }

    /// 供 2 秒动态刷新用的充电/放电功率（标签会随插拔在“充电功率/放电功率”间切换）。
    /// 已并入下面的 extraBatteryDynamicValues()（整组电池补充项一起刷），
    /// 这里不再单独提供，避免同一次刷新调两次 IOKit。

    /// 电池补充项动态值（2 秒定时刷新用，F3）：容量 / 设计容量 / 循环次数 /
    /// 温度 / 充放电功率 / 健康度，全部参与动态刷新，不再只停在首次打开那一刻。
    /// 与 extraBatteryItems() 用完全相同的读取逻辑现算，label 与静态项一字不差
    ///（充放电功率的 label 会随插拔切换，刷新合并逻辑在 ContentView 里已处理）。
    /// IOKit 读不到时整组返回“未获得数据”，下一次刷新再试。
    static func extraBatteryDynamicValues() -> [DynamicValue] {
        let props = dx1SmartBatteryProperties()
        let maxCapacity = props.flatMap { dx1BatteryInt($0, "MaxCapacity") }
        let designCapacity = props.flatMap { dx1BatteryInt($0, "DesignCapacity") }
        let cycleCount = props.flatMap { dx1BatteryInt($0, "CycleCount") }
        let temperatureRaw = props.flatMap { dx1BatteryInt($0, "Temperature") }
        let powerItem = dx1PowerItem(props: props)

        let maxCapacityText = maxCapacity.map { "\($0) mAh" } ?? "未获得数据"
        let designCapacityText = designCapacity.map { "\($0) mAh" } ?? "未获得数据"
        let cycleCountText = cycleCount.map { "\($0) 次" } ?? "未获得数据"
        let temperatureText = temperatureRaw.map { String(format: "%.1f°C", Double($0) / 100.0) } ?? "未获得数据"
        let healthText: String
        if let maxCapacity, let designCapacity, designCapacity > 0 {
            healthText = String(format: "%.0f%%", Double(maxCapacity) / Double(designCapacity) * 100.0)
        } else {
            healthText = "未获得数据"
        }

        return [
            DynamicValue(section: "电池", label: "电池容量", value: maxCapacityText),
            DynamicValue(section: "电池", label: "设计容量", value: designCapacityText),
            DynamicValue(section: "电池", label: "循环次数", value: cycleCountText),
            DynamicValue(section: "电池", label: "电池温度", value: temperatureText),
            DynamicValue(section: "电池", label: powerItem.label, value: powerItem.value),
            DynamicValue(section: "电池", label: "电池健康度", value: healthText)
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

    /// 系统启动时间：开机时刻 = 现在 − systemUptime，格式 yyyy-MM-dd HH:mm:ss。
    private static func dx1BootDateText() -> String {
        let bootDate = Date(timeIntervalSinceNow: -ProcessInfo.processInfo.systemUptime)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: bootDate)
    }
}
