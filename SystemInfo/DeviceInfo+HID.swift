import Foundation
import CoreFoundation
import Darwin

// MARK: - HID PMU 传感器（充电器输入功率 + 充电器信息 + 电池温度中位数）
//
// 做法参考开源项目 MiniWatts（Apache 2.0，见 MINIWATTS_UI_RESEARCH.md §5）：
// IOHIDEventSystemClient 枚举 HID 服务，按 SMC 键（LocationID 里的四字键）取值，
// 再按 MiniWatts 的 PowerSnapshot 思路合并、换算。没有整文件复制，按我们的
// 规矩重写：iOS 16+、Swift 5.0、@StateObject，不用 @Observable。
//
// 读到的键（列出来，真机上能读到哪些以实测为准，读不到的按文案规则显示）：
//   充电器输入：VQ0u（USB-C 输入电压）× IQ0u（USB-C 输入电流）= 充电器输入功率；
//               VQ1u（无线线圈电压），IQ1u（无线输入电流）——无线充电没有
//               输入电流传感器，只有电压，所以无线输入功率显示“—”；
//   入电池轨：  IQ0B（入电池电流）、VQ0l / VP0u（电池侧电压），只用来判断
//               输入功率是否“不完整”（入电池功率 > 输入功率 × 1.2 且多 1.5 W 以上
//               时，输入读数不可信，记 partialInputWatts，不参与任何派生计算）；
//   电池温度：  TG0B / TG0C / TG0H / TG0V，4 个都读到才取中位数，少一个就
//               不用中位数（调用方退回 AppleSmartBattery 注册表单点 Temperature）；
//   充电 IC：   TQ0j / TQ0d（取最热的那个显示）；
//   温度哨兵：  -40…150 °C 以外的温度读数不是温度，是哨兵/计数器，直接丢掉；
//               名字含 tcal 的是校准常数（iPhone 17 上恒定 51.8 °C），不参与
//               最热/中位数排名。
//   iOS 27 同一个键会通过两个服务发布：同键读数取平均，绝不相加。
//
// 注意（MiniWatts 注释里明确写了的坑）：
//   iPhone 18 Pro Max（iPhone19,x）在 >30W 有线充电时只读到一半功率
//   （第二路充电传感器不覆盖，VQ0u 电压是对的、IQ0u 电流只有实际一半）。
//   这里只在代码里留注释、并用 dx6ReadsHalfAtHighPower 供线缆电阻推导时
//   避开可疑数据；UI 上不特殊处理、不挂警告、不修正数字。
//   （17 Pro Max 上未验证——Suzuki 的主力机是 17 Pro Max，待真机验证。）
//
// 沙盒说明：我们是侧载/越狱安装，HID 在沙盒里能读（ios-charging-monitor
//   本身就是开发签名的，也能读），不用 entitlement。
// 单客户端：同一进程里只能有一个 IOHIDEventSystemClient 能读到真值，
//   再建一个全读 NaN——所以全 App 共用 dx6HIDClient.shared 一个实例，
//   读操作用 NSLock 串行化。
// 句柄/函数指针做成 static let 只解析一次（照 mgCopyAnswerFn 的样子，
//   别每次调用都 dlopen/dlsym）。快照带 2 秒缓存：主列表、电源标签、
//   温度标签、充电器标签都在 2 秒节奏里读，同一窗口内只读一次 HID。

// MARK: - 快照数据（纯值类型，跨线程安全传递）

/// 一路温度传感器读数。
struct HIDTempReading {
    let name: String
    let key: String
    let value: Double
    /// 名字含 tcal：校准常数，不是实时温度。
    let isCalibration: Bool
}

/// PD 档位（UsbHvcMenu 里的一档）。
struct HIDAdapterProfile {
    let index: Int
    let voltageMillivolts: Int
    let currentMilliamps: Int
    var watts: Double { Double(voltageMillivolts) * Double(currentMilliamps) / 1_000_000.0 }
}

/// 充电器信息（IOPSCopyExternalPowerAdapterDetails，缺失时用
/// AppleSmartBattery 注册表里的 AdapterDetails / AppleRawAdapterDetails 补）。
struct HIDAdapterInfo {
    let name: String?
    let manufacturer: String?
    let model: String?
    let serial: String?
    let source: String?
    let powerTier: Int?
    /// 协商电压/电流（毫伏/毫安）：这是协商上限，不是实时功率，别当实时值显示。
    let voltageMillivolts: Int?
    let currentMilliamps: Int?
    /// 标称额定功率（Watts 键，或协商档位，或协商电压 × 电流）。
    let wattsRated: Double?
    /// 协商电压 × 协商电流（上限）。
    let ceilingWatts: Double?
    let profiles: [HIDAdapterProfile]
    let negotiatedIndex: Int?

    /// 当前协商中的档位：先按 UsbHvcHvcIndex 找，找不到就用协商电压/电流拼一档。
    var negotiatedProfile: HIDAdapterProfile? {
        if let negotiatedIndex,
           let profile = profiles.first(where: { $0.index == negotiatedIndex }) {
            return profile
        }
        if let voltageMillivolts, let currentMilliamps, voltageMillivolts > 0 {
            return HIDAdapterProfile(index: -1, voltageMillivolts: voltageMillivolts, currentMilliamps: currentMilliamps)
        }
        return nil
    }
}

/// 一次 HID 读数的全部结果。nil = 这次没读到（不是 0），调用方按文案规则显示。
struct HIDPowerSnapshot {
    let hidAvailable: Bool
    let serviceCount: Int
    /// 有线输入轨（VQ0u / IQ0u）。
    let inputVolts: Double?
    let inputAmps: Double?
    /// 充电器输入功率（VQ0u × IQ0u；无线时为 nil，见 isWireless）。
    /// 输入被判定为“不完整”时也为 nil，实测值在 partialInputWatts 里。
    let inputWatts: Double?
    /// 输入传感器乘出来、但入电池功率比它大得离谱时的实测值：不可信，
    /// 只留给界面写一句原因，不参与积分、效率、分流等任何派生计算。
    let partialInputWatts: Double?
    /// 无线输入轨（VQ1u / IQ1u，IQ1u 通常不存在）。
    let wirelessVolts: Double?
    let wirelessAmps: Double?
    /// 电池轨（VQ0l / VP0u × IQ0B，供充电器标签“实时轨”显示）。
    let batteryRailVolts: Double?
    let batteryRailAmps: Double?
    /// 有线轨没读数、无线轨有电压：无线充电中。
    let isWireless: Bool
    /// 电池温度中位数（TG0B/TG0C/TG0H/TG0V 4 个全读到时才有，否则为 nil，
    /// 调用方退回注册表单点 Temperature）。
    let batteryTempMedian: Double?
    /// 4 个电池温度键里这次读到了几个。
    let batteryTempKeyCount: Int
    let batteryTempValues: [Double]
    let hottestTemp: Double?
    let hottestTempName: String?
    let chargerTemp: Double?
    let chargerTempName: String?
    /// 全部合 plausibility 的温度读数（已去重合并，含 tcal，调用方自行标注）。
    let tempSensors: [HIDTempReading]
    let adapter: HIDAdapterInfo?

    static let empty = HIDPowerSnapshot(
        hidAvailable: false, serviceCount: 0,
        inputVolts: nil, inputAmps: nil, inputWatts: nil, partialInputWatts: nil,
        wirelessVolts: nil, wirelessAmps: nil,
        batteryRailVolts: nil, batteryRailAmps: nil, isWireless: false,
        batteryTempMedian: nil, batteryTempKeyCount: 0, batteryTempValues: [],
        hottestTemp: nil, hottestTempName: nil,
        chargerTemp: nil, chargerTempName: nil,
        tempSensors: [], adapter: nil)
}

// MARK: - HID 客户端（全 App 唯一实例）

/// IOHIDEventSystemClient 的 Swift 封装（dlopen + dlsym，不直接链接 IOKit）。
/// 用法：只用 DeviceInfo.dx6HIDSnapshot() 读（带 2 秒缓存），不要直接建实例。
private final class dx6HIDClient {
    static let shared: dx6HIDClient? = dx6HIDClient()

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary?) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double
    private typealias CopyAdapterDetailsFn = @convention(c) () -> Unmanaged<CFDictionary>?

    /// kIOHIDEventTypePower = 25，kIOHIDEventTypeTemperature = 15。
    private static let powerEventType: Int64 = 25
    private static let temperatureEventType: Int64 = 15
    private static let powerUsagePage = 0xff08
    private static let vendorUsagePage = 0xff00

    /// 温度读数只认这个范围：超出的一定是哨兵/计数器，不是温度。
    static let plausibleCelsius = -40.0...150.0

    private struct Service {
        let ref: CFTypeRef
        let name: String
        let key: String
        let usagePage: Int
        let usage: Int
        let eventType: Int64
    }

    private struct Reading {
        let name: String
        let kind: Int
        let value: Double
        let key: String
    }

    private static let iokitHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL)

    private let client: CFTypeRef
    private let setMatching: SetMatchingFn
    private let copyServices: CopyServicesFn
    private let copyProperty: CopyPropertyFn
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private let copyAdapterDetails: CopyAdapterDetailsFn?

    private let lock = NSLock()
    private var services: [Service] = []
    private var lastRescan = Date.distantPast

    private init?() {
        guard let handle = Self.iokitHandle else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }
        guard let create = sym("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let copyProperty = sym("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let getFloat = sym("IOHIDEventGetFloatValue", GetFloatFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue()
        else { return nil }
        self.client = client
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        self.copyAdapterDetails = sym("IOPSCopyExternalPowerAdapterDetails", CopyAdapterDetailsFn.self)
        rescan()
    }

    deinit {
        for service in services { Unmanaged.passUnretained(service.ref).release() }
    }

    /// 读一次完整快照（调用方是 DeviceInfo.dx6HIDSnapshot，带 2 秒缓存）。
    /// 全程持锁：setMatching 会改客户端状态，CopyEvent 读服务，两者不能
    /// 和另一线程的 rescan 交错。
    func dx6ReadSnapshot() -> HIDPowerSnapshot {
        lock.lock()
        defer { lock.unlock() }
        rescanIfNeeded()
        let readings = Self.mergingCopies(read())
        return buildSnapshot(readings: readings)
    }

    // MARK: 枚举与读取

    /// 充电器的传感器只在插上后才出现：服务列表空了、或上次枚举超过 30 秒就重枚举。
    private func rescanIfNeeded() {
        if services.isEmpty || Date().timeIntervalSince(lastRescan) > 30 {
            rescan()
        }
    }

    private func rescan() {
        for service in services { Unmanaged.passUnretained(service.ref).release() }
        var found: [Service] = []
        found += discover(matching: ["PrimaryUsagePage": Self.powerUsagePage],
                          eventType: Self.powerEventType)
        found += discover(matching: ["PrimaryUsagePage": Self.vendorUsagePage, "PrimaryUsage": 5],
                          eventType: Self.temperatureEventType)
        services = found
        lastRescan = Date()
    }

    private func discover(matching: [String: Any], eventType: Int64) -> [Service] {
        setMatching(client, matching as CFDictionary)
        let refs = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return refs.map { ref in
            // 服务引用自己 retain 一份（Unmanaged.passRetained，Swift 里不能直接调
            // CFRetain）：CopyServices 返回的数组释放后，里面的服务引用不能跟着
            // 失效；rescan / deinit 时再 release（等价于 CFRelease）。
            _ = Unmanaged.passRetained(ref)
            func number(_ key: String) -> Int {
                (copyProperty(ref, key as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            }
            let name = copyProperty(ref, "Product" as CFString)?.takeRetainedValue() as? String ?? "?"
            let location = (copyProperty(ref, "LocationID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint32Value ?? 0
            return Service(ref: ref,
                           name: name,
                           key: Self.smcKey(location),
                           usagePage: number("PrimaryUsagePage"),
                           usage: number("PrimaryUsage"),
                           eventType: eventType)
        }
    }

    /// 读全部服务的当前值：NaN（没插电、轨没上电）直接跳过，不显示成 0。
    private func read() -> [Reading] {
        services.compactMap { service in
            guard let event = copyEvent(service.ref, service.eventType, 0, 0)?.takeRetainedValue() else { return nil }
            let value = getFloat(event, Int32(service.eventType << 16))
            guard value.isFinite else { return nil }
            return Reading(name: service.name, kind: service.usage, value: value, key: service.key)
        }
    }

    /// LocationID 里 packed 的四字 SMC 键（如 0x49513075 = "IQ0u"）；
    /// 不是四个可打印 ASCII 字符时返回 ""（不是每个服务都是 SMC 端点，
    /// 顺序号不能编造成键）。
    private static func smcKey(_ location: UInt32) -> String {
        let bytes = withUnsafeBytes(of: location.bigEndian) { Array($0) }
        guard location != 0, bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// 同键多份服务取平均（iOS 27 每个键发两份，是同一信号先后两次读数，
    /// 不是两条路，绝不能相加）；无键的读数原样通过。
    private static func mergingCopies(_ sensors: [Reading]) -> [Reading] {
        struct Identity: Hashable { let key: String; let kind: Int }
        var sums: [Identity: (total: Double, count: Int)] = [:]
        for reading in sensors where !reading.key.isEmpty {
            let identity = Identity(key: reading.key, kind: reading.kind)
            let sum = sums[identity] ?? (0, 0)
            sums[identity] = (sum.total + reading.value, sum.count + 1)
        }
        guard sums.values.contains(where: { $0.count > 1 }) else { return sensors }
        var emitted = Set<Identity>()
        return sensors.compactMap { reading in
            guard !reading.key.isEmpty else { return reading }
            let identity = Identity(key: reading.key, kind: reading.kind)
            guard emitted.insert(identity).inserted, let sum = sums[identity] else { return nil }
            guard sum.count > 1 else { return reading }
            return Reading(name: reading.name, kind: reading.kind,
                           value: sum.total / Double(sum.count), key: reading.key)
        }
    }

    // MARK: 快照组装

    private func buildSnapshot(readings: [Reading]) -> HIDPowerSnapshot {
        var byName: [String: Reading] = [:]
        var byKey: [String: Reading] = [:]
        for reading in readings {
            if byName[reading.name] == nil { byName[reading.name] = reading }
            if !reading.key.isEmpty, byKey[reading.key] == nil { byKey[reading.key] = reading }
        }
        func sensor(_ key: String, _ name: String) -> Double? {
            (byKey[key] ?? byName[name])?.value
        }
        func rail(_ kind: Int, _ fragments: [String]) -> Double? {
            readings.first { reading in
                reading.kind == kind && fragments.contains { reading.name.localizedCaseInsensitiveContains($0) }
            }?.value
        }

        let usbVoltage = sensor("VQ0u", "Charger VQ0u") ?? rail(3, ["VQ0u"])
        let usbCurrent = sensor("IQ0u", "Charger IQ0u") ?? rail(2, ["IQ0u"])
        // 无线线圈落在充电 IC 的第二路上游端口，名里只有 "Q1u" 稳定；
        // 无线只有电压、没有电流传感器（各机型实测都如此）。
        let coilVoltage = byKey["VQ1u"]?.value ?? rail(3, ["Q1u"])
        let coilCurrent = byKey["IQ1u"]?.value ?? rail(2, ["Q1u"])
        let cellCurrent = sensor("IQ0B", "Charger IQ0B") ?? rail(2, ["IQ0B"])
        let cellVoltage = sensor("VQ0l", "Charger VQ0l")
            ?? sensor("VP0u", "PMU VP0u")
            ?? rail(3, ["VQ0l", "VP0u"])

        let isWireless = usbVoltage == nil && coilVoltage != nil
        var sensedInputWatts: Double?
        if let voltage = usbVoltage, let current = usbCurrent, voltage > 0.5, current >= 0 {
            sensedInputWatts = voltage * current
        } else if let voltage = coilVoltage, let current = coilCurrent, voltage > 0.5, current >= 0 {
            sensedInputWatts = voltage * current
        }
        // 入电池功率比输入功率大得离谱 → 输入读数一定不完整（第二路没覆盖到），
        // 记 partial，不信任、不积分、不算效率。入电池功率用 HID 轨算，
        // 轨没有时跳过这个判断、直接信任输入读数。
        var inputWatts = sensedInputWatts
        var partialInputWatts: Double?
        if let sensed = sensedInputWatts,
           let cellI = cellCurrent, let cellV = cellVoltage {
            let cellWatts = cellI * cellV
            if cellWatts > sensed * 1.2 && cellWatts - sensed > 1.5 {
                inputWatts = nil
                partialInputWatts = sensed
            }
        }

        // 温度：只认合 plausibility 的；tcal 是校准常数，不参与最热/中位数。
        let tempReadings: [HIDTempReading] = readings
            .filter { $0.kind == 5 && Self.plausibleCelsius.contains($0.value) }
            .map { HIDTempReading(name: $0.name, key: $0.key, value: $0.value,
                                  isCalibration: $0.name.localizedCaseInsensitiveContains("tcal")) }
        let liveTemps = tempReadings.filter { !$0.isCalibration }
        let hottest = liveTemps.max(by: { $0.value < $1.value })
        let chargerTemps = liveTemps.filter { $0.name.localizedCaseInsensitiveContains("TQ0") }
        let chargerHottest = chargerTemps.max(by: { $0.value < $1.value })

        // 电池温度：TG0B / TG0C / TG0H / TG0V 4 个全读到才取中位数
        //（TG0B 充电时偏高 1–13 °C，取最大值会虚高，取中位数才稳）。
        let batteryKeys = ["TG0B", "TG0C", "TG0H", "TG0V"]
        let batteryValues = batteryKeys.compactMap { byKey[$0]?.value }
            .filter { Self.plausibleCelsius.contains($0) }
        let batteryMedian: Double? = batteryValues.count == 4 ? Self.median(batteryValues) : nil

        return HIDPowerSnapshot(
            hidAvailable: true, serviceCount: services.count,
            inputVolts: usbVoltage, inputAmps: usbCurrent,
            inputWatts: inputWatts, partialInputWatts: partialInputWatts,
            wirelessVolts: coilVoltage, wirelessAmps: coilCurrent,
            batteryRailVolts: cellVoltage, batteryRailAmps: cellCurrent,
            isWireless: isWireless,
            batteryTempMedian: batteryMedian, batteryTempKeyCount: batteryValues.count,
            batteryTempValues: batteryValues,
            hottestTemp: hottest?.value, hottestTempName: hottest?.name,
            chargerTemp: chargerHottest?.value, chargerTempName: chargerHottest?.name,
            tempSensors: tempReadings, adapter: buildAdapterInfo())
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return (sorted[mid - 1] + sorted[mid]) / 2.0
    }

    // MARK: 充电器信息

    /// IOPSCopyExternalPowerAdapterDetails（powerd 的 PD 握手全量）为主；
    /// 拿不到时用 AppleSmartBattery 注册表里的 AdapterDetails /
    /// AppleRawAdapterDetails 补缺的键。两处都没有 → adapter 为 nil。
    private func buildAdapterInfo() -> HIDAdapterInfo? {
        var dict = copyAdapterDetails?()?.takeRetainedValue() as? [String: Any]
        if let fallback = DeviceInfo.dx6BatteryRegistryAdapterDetails() {
            if dict == nil {
                dict = fallback
            } else {
                for (key, value) in fallback where dict?[key] == nil {
                    dict?[key] = value
                }
            }
        }
        guard let adapter = dict else { return nil }
        func int(_ key: String) -> Int? {
            (adapter[key] as? NSNumber)?.intValue
        }
        func string(_ key: String) -> String? {
            adapter[key] as? String
        }
        let voltageMillivolts = int("Voltage") ?? int("AdapterVoltage")
        let currentMilliamps = int("Current")
        let ceilingWatts: Double?
        if let voltageMillivolts, let currentMilliamps,
           voltageMillivolts > 0, currentMilliamps > 0 {
            ceilingWatts = Double(voltageMillivolts) * Double(currentMilliamps) / 1_000_000.0
        } else {
            ceilingWatts = nil
        }
        // UsbHvcMenu：全 1（65535 mV × 65535 mA）是占位符不是档位，直接滤掉。
        var profiles: [HIDAdapterProfile] = []
        if let menu = adapter["UsbHvcMenu"] as? [[String: Any]] {
            for entry in menu {
                guard let v = (entry["MaxVoltage"] as? NSNumber)?.intValue,
                      let c = (entry["MaxCurrent"] as? NSNumber)?.intValue,
                      v > 0, c > 0, v != 0xFFFF, c != 0xFFFF else { continue }
                profiles.append(HIDAdapterProfile(
                    index: (entry["Index"] as? NSNumber)?.intValue ?? 0,
                    voltageMillivolts: v, currentMilliamps: c))
            }
            profiles.sort { $0.voltageMillivolts < $1.voltageMillivolts }
        }
        let wattsRated: Double?
        if let watts = int("Watts") {
            wattsRated = Double(watts)
        } else if let negotiated = profiles.first(where: { $0.index == (int("UsbHvcHvcIndex") ?? -999) }) {
            wattsRated = negotiated.watts
        } else {
            wattsRated = ceilingWatts
        }
        var source: String?
        if let text = string("Source") {
            source = text
        } else if let number = adapter["Source"] as? NSNumber {
            source = "Source \(number.intValue)"
        }
        return HIDAdapterInfo(
            name: string("Name") ?? string("Description"),
            manufacturer: string("Manufacturer"),
            model: adapter["Model"].map { String(describing: $0) },
            serial: string("SerialString"),
            source: source,
            powerTier: int("AdapterPowerTier"),
            voltageMillivolts: voltageMillivolts,
            currentMilliamps: currentMilliamps,
            wattsRated: wattsRated,
            ceilingWatts: ceilingWatts,
            profiles: profiles,
            negotiatedIndex: int("UsbHvcHvcIndex"))
    }
}

// MARK: - 对外入口（DeviceInfo，带 2 秒缓存）

extension DeviceInfo {

    /// iPhone 18 Pro 世代（iPhone19,x）：有线充电 >30W 时输入读数约只有
    /// 实际一半（MiniWatts 两名用户用 inline 表实测：14.55 V × 2.99 A，
    /// IQ0u 只读到 1.513 A）。这里只作线缆电阻推导的数据守卫，不在 UI
    /// 上挂警告、不修正数字。17 Pro Max 上未验证。
    static let dx6ReadsHalfAtHighPower: Bool = {
        DeviceInfo.machineIdentifier().hasPrefix("iPhone19,")
    }()

    private static let dx6SnapshotLock = NSLock()
    private static var dx6CachedSnapshot: HIDPowerSnapshot?
    private static var dx6CachedSnapshotDate = Date.distantPast

    /// 读一次 HID 快照。2 秒内重复调用直接返回缓存——主列表、电源、温度、
    /// 充电器四个地方都在 2 秒节奏里读，同一窗口内只做一次 HID I/O。
    /// HID 读不到（客户端建不出来、沙盒挡住）时返回 .empty，调用方按
    /// 文案规则显示“未获得数据”，绝不崩溃、绝不编数。
    static func dx6HIDSnapshot() -> HIDPowerSnapshot {
        dx6SnapshotLock.lock()
        defer { dx6SnapshotLock.unlock() }
        if let cached = dx6CachedSnapshot,
           Date().timeIntervalSince(dx6CachedSnapshotDate) < 2.0 {
            return cached
        }
        let fresh = dx6HIDClient.shared?.dx6ReadSnapshot() ?? .empty
        dx6CachedSnapshot = fresh
        dx6CachedSnapshotDate = Date()
        return fresh
    }
}
