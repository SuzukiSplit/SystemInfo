import UIKit
import Network
import Darwin

// MARK: - 数据模型

/// 一条信息（value 是 var，定时刷新只改动态值时用）
/// id 用 label（组内唯一）：全量刷新后 id 不变，List 不会把所有行当成新行重建（H6）。
/// 原先 id 是每次 init 现生成的 UUID，全量刷新后所有行 id 全变，全部重建。
struct InfoItem: Identifiable {
    var id: String { label }
    let label: String
    var value: String
}

/// 一组信息（对应界面上的一个分组）
/// id 用 title（全 App 唯一），同上，全量刷新后分组不重建（H6）。
struct InfoSection: Identifiable {
    var id: String { title }
    let title: String
    var items: [InfoItem]
}

/// 机型信息（数据来源：kudit/Device 开源框架
/// Sources/Models/iPhones.swift 的 identifiers / officialName / cpu /
/// introduction / launchOSVersion / unsupportedOSVersion，
/// Sources/Screen.swift 的 ppi；只取数据，用自己的结构实现）
struct DeviceModelInfo {
    let name: String        // 中文型号，如 iPhone 15 Pro Max
    let ppi: Int            // 屏幕 PPI
    let chip: String        // 芯片，如 A17 Pro
    let releaseDate: String // 发布日期，如 2023-09-22
    let minOS: String       // 出厂系统版本，如 17.0.2
    let maxOS: String?      // 最高支持系统版本，nil 表示仍在支持
}

/// 一个动态值（定时刷新只更新这些，静态值不动）
struct DynamicValue {
    let section: String
    let label: String
    let value: String
}

// MARK: - 信息收集

/// 只用 App Store 允许的公开 API 收集系统信息。
/// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、但能用 →“未获得数据”；
/// “不可用”只留给真正没有这项能力/接口的情况。任何一项拿不到都不崩溃。
enum DeviceInfo {

    /// 收集全部六组信息（首次加载、下拉刷新用）
    /// 注意：只在后台线程调用——内部会等网络状态（首次最多 2 秒），
    /// 并为 CPU 占用采一次基线（约 0.2 秒）。
    static func collectAll() -> [InfoSection] {
        // V2-F8：首次收集先启动传感器、等首个回调（最多 0.5 秒）再拼 sensorSection()，
        // 否则首屏 5 项必是“未获得数据”。只等第一次，后续 collectAll（下拉刷新）
        // 与 collectDynamic（2 秒定时）都不等。dx4PrimeFromLive 保留在 SensorsMedia 里。
        if sensorPrimeFirstTime() {
            _ = sensorSection() // 只为触发 dx4NoteRead 启动传感器，结果丢弃
            Thread.sleep(forTimeInterval: 0.5)
        }
        // 先采一次 CPU 基线和网络字节基线，0.2 秒后再采一次，这样设备组第一次就能显示占用率和网速
        _ = cpuUsage()
        _ = networkSpeed()
        Thread.sleep(forTimeInterval: 0.2)
        // 现有六组，末尾追加各线的扩展项
        var device = deviceSection()
        device.items += extraDeviceItems()
        var battery = batterySection()
        battery.items += extraBatteryItems()
        var storage = storageSection()
        storage.items += extraStorageItems()
        var memory = memorySection()
        memory.items += extraMemoryItems()
        var network = networkSection()
        network.items += extraNetworkItems()
        var screen = screenSection()
        screen.items += extraScreenItems()
        // 新分组按清单顺序排在现有六组后面：传感器、CPU、系统、音频、蓝牙、已安装 App
        return [
            device,
            battery,
            storage,
            memory,
            network,
            screen,
            sensorSection(),
            cpuSection(),
            systemSection(),
            audioSection(),
            bluetoothSection(),
            installedAppsSection()
        ]
    }

    /// V2-F8：传感器首屏预热只做一次的标记（NSLock 保护，collectAll 在后台线程跑）。
    private static let sensorPrimeLock = NSLock()
    private static var sensorPrimeDone = false

    /// 第一次调用返回 true（并记下已做过），之后一律返回 false。
    private static func sensorPrimeFirstTime() -> Bool {
        sensorPrimeLock.lock()
        defer { sensorPrimeLock.unlock() }
        if sensorPrimeDone { return false }
        sensorPrimeDone = true
        return true
    }

    /// 在主线程执行一段代码（H5）：已在主线程就直接执行，否则同步跳到主线程。
    /// collectAll 在后台线程跑，但 UITextInputMode.activeInputModes 这类 UIKit 调用
    /// 必须在主线程执行（还会触发键盘扩展加载）；不用这个 helper 直接调有版本相关风险。
    /// 主线程不会被阻塞等后台任务（refresh 用 await，不占主线程），所以不会死锁。
    static func mainSync<T>(_ work: () -> T) -> T {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    /// 只收集动态值（定时刷新用，不碰静态值），共 31 个
    /// （10 基础 + 8 电池 + 5 内存 + 8 传感器/媒体，V2-F6：原注释 29 漏数了新加的电压/电流 2 项）
    static func collectDynamic() -> [DynamicValue] {
        return [
            DynamicValue(section: "设备", label: "CPU 占用", value: cpuUsageText()),
            DynamicValue(section: "设备", label: "运行时间", value: uptimeText()),
            DynamicValue(section: "电池", label: "电量", value: batteryLevelText()),
            DynamicValue(section: "电池", label: "充电状态", value: batteryStateText()),
            DynamicValue(section: "存储", label: "已用", value: storageUsedText()),
            DynamicValue(section: "存储", label: "可用", value: storageAvailableText()),
            DynamicValue(section: "内存", label: "可用内存", value: freeMemoryText()),
            DynamicValue(section: "网络", label: "连接类型", value: NetworkMonitor.shared.cachedTypeNow()),
            DynamicValue(section: "网络", label: "IP 地址", value: ipAddress()),
            DynamicValue(section: "网络", label: "实时速度", value: networkSpeedText())
        ] + extraBatteryDynamicValues() + extraMemoryDynamicValues() + sensorsMediaDynamicValues()
    }

    /// 只收集电池组动态值（供电池详情页用，V2-H3）：
    /// 电量 + 充电状态 + extraBatteryDynamicValues() 的 8 项，共 10 项。
    /// 不跑 CPU / 内存 / 网络 / 传感器采集，所以不碰 previousCPULoad /
    /// previousNetBytes 基线（V2-H2 的互偷根源之一）。不改 collectDynamic() 的行为。
    static func collectBatteryDynamic() -> [DynamicValue] {
        return [
            DynamicValue(section: "电池", label: "电量", value: batteryLevelText()),
            DynamicValue(section: "电池", label: "充电状态", value: batteryStateText())
        ] + extraBatteryDynamicValues()
    }

    /// 把全部信息拼成一段格式化的中文文本（用于复制/分享）
    static func formattedText(sections: [InfoSection]) -> String {
        var lines: [String] = ["系统信息", ""]
        for section in sections {
            lines.append("[\(section.title)]")
            for item in section.items {
                lines.append("\(item.label)：\(item.value)")
            }
            lines.append("")
        }
        // 去掉末尾多余的空行
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    // MARK: - 设备

    private static func deviceSection() -> InfoSection {
        let machine = machineIdentifier()
        let model = modelTable[machine]
        let cores = ProcessInfo.processInfo.processorCount
        return InfoSection(title: "设备", items: [
            // V2-H1：UIDevice 必须在主线程读（collectAll 在后台线程跑），走 mainSync。
            InfoItem(label: "设备名称", value: mainSync { UIDevice.current.name }),
            InfoItem(label: "型号", value: model?.name ?? machine),
            InfoItem(label: "机型标识", value: machine),
            InfoItem(label: "芯片", value: model?.chip ?? "未获得数据"),
            InfoItem(label: "发布日期", value: model?.releaseDate ?? "未获得数据"),
            InfoItem(label: "系统版本", value: mainSync { "iOS \(UIDevice.current.systemVersion)" }),
            InfoItem(label: "系统版本范围", value: osRangeText(for: model)),
            InfoItem(label: "处理器核心数", value: cores > 0 ? "\(cores) 核" : "未获得数据"),
            InfoItem(label: "CPU 占用", value: cpuUsageText()),
            InfoItem(label: "运行时间", value: uptimeText())
        ])
    }

    /// 系统版本范围，如“iOS 8 – iOS 13”或“iOS 17.0.2 – 仍在支持”
    private static func osRangeText(for model: DeviceModelInfo?) -> String {
        guard let model else { return "未获得数据" }
        if let maxOS = model.maxOS {
            return "iOS \(model.minOS) – iOS \(maxOS)"
        }
        return "iOS \(model.minOS) – 仍在支持"
    }

    /// 机型标识，如 iPhone16,2
    /// 第二次 sysctlbyname 也检查返回值（H16）：失败时 machine 全是 0，
    /// String(cString:) 会返回 ""，设备分组“型号”行显示空白。
    static func machineIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "未获得数据" }
        var machine = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &machine, &size, nil, 0) == 0 else { return "未获得数据" }
        return String(cString: machine)
    }

    /// 机型对照表：机型标识 -> 机型信息
    /// 数据来源：kudit/Device（见 DeviceModelInfo 的注释）
    /// 覆盖 iPhone 6 到 iPhone 18 全系，共 54 个机型标识、44 款机型；
    /// 查不到的机型显示原始标识，PPI / 芯片 / 发布日期 / 系统版本范围显示“未获得数据”。
    static let modelTable: [String: DeviceModelInfo] = [
        // iPhone 6 / 6 Plus（2014）
        "iPhone7,2": DeviceModelInfo(name: "iPhone 6", ppi: 326, chip: "A8", releaseDate: "2014-09-19", minOS: "8", maxOS: "13"),
        "iPhone7,1": DeviceModelInfo(name: "iPhone 6 Plus", ppi: 401, chip: "A8", releaseDate: "2014-09-19", minOS: "8", maxOS: "13"),
        // iPhone 6s / 6s Plus（2015）
        "iPhone8,1": DeviceModelInfo(name: "iPhone 6s", ppi: 326, chip: "A9", releaseDate: "2015-09-25", minOS: "9.0.1", maxOS: "16"),
        "iPhone8,2": DeviceModelInfo(name: "iPhone 6s Plus", ppi: 401, chip: "A9", releaseDate: "2015-09-25", minOS: "9.0.1", maxOS: "16"),
        // iPhone SE（第 1 代，2016）
        "iPhone8,4": DeviceModelInfo(name: "iPhone SE（第 1 代）", ppi: 326, chip: "A9", releaseDate: "2016-03-31", minOS: "9.3", maxOS: "16"),
        // iPhone 7 / 7 Plus（2016）
        "iPhone9,1": DeviceModelInfo(name: "iPhone 7", ppi: 326, chip: "A10 Fusion", releaseDate: "2016-09-16", minOS: "10", maxOS: "16"),
        "iPhone9,3": DeviceModelInfo(name: "iPhone 7", ppi: 326, chip: "A10 Fusion", releaseDate: "2016-09-16", minOS: "10", maxOS: "16"),
        "iPhone9,2": DeviceModelInfo(name: "iPhone 7 Plus", ppi: 401, chip: "A10 Fusion", releaseDate: "2016-09-16", minOS: "10", maxOS: "16"),
        "iPhone9,4": DeviceModelInfo(name: "iPhone 7 Plus", ppi: 401, chip: "A10 Fusion", releaseDate: "2016-09-16", minOS: "10", maxOS: "16"),
        // iPhone 8 / 8 Plus（2017）
        "iPhone10,1": DeviceModelInfo(name: "iPhone 8", ppi: 326, chip: "A11 Bionic", releaseDate: "2017-09-22", minOS: "11", maxOS: "17"),
        "iPhone10,4": DeviceModelInfo(name: "iPhone 8", ppi: 326, chip: "A11 Bionic", releaseDate: "2017-09-22", minOS: "11", maxOS: "17"),
        "iPhone10,2": DeviceModelInfo(name: "iPhone 8 Plus", ppi: 401, chip: "A11 Bionic", releaseDate: "2017-09-22", minOS: "11", maxOS: "17"),
        "iPhone10,5": DeviceModelInfo(name: "iPhone 8 Plus", ppi: 401, chip: "A11 Bionic", releaseDate: "2017-09-22", minOS: "11", maxOS: "17"),
        // iPhone X（2017）
        "iPhone10,3": DeviceModelInfo(name: "iPhone X", ppi: 458, chip: "A11 Bionic", releaseDate: "2017-11-03", minOS: "11.1", maxOS: "17"),
        "iPhone10,6": DeviceModelInfo(name: "iPhone X", ppi: 458, chip: "A11 Bionic", releaseDate: "2017-11-03", minOS: "11.1", maxOS: "17"),
        // iPhone XS / XS Max / XR（2018）
        "iPhone11,2": DeviceModelInfo(name: "iPhone XS", ppi: 458, chip: "A12 Bionic", releaseDate: "2018-09-21", minOS: "12", maxOS: "26"),
        "iPhone11,4": DeviceModelInfo(name: "iPhone XS Max", ppi: 458, chip: "A12 Bionic", releaseDate: "2018-09-21", minOS: "12", maxOS: "26"),
        "iPhone11,6": DeviceModelInfo(name: "iPhone XS Max", ppi: 458, chip: "A12 Bionic", releaseDate: "2018-09-21", minOS: "12", maxOS: "26"),
        "iPhone11,8": DeviceModelInfo(name: "iPhone XR", ppi: 326, chip: "A12 Bionic", releaseDate: "2018-10-26", minOS: "12", maxOS: "26"),
        // iPhone 11 全系（2019）
        "iPhone12,1": DeviceModelInfo(name: "iPhone 11", ppi: 326, chip: "A13 Bionic", releaseDate: "2019-09-20", minOS: "13", maxOS: nil),
        "iPhone12,3": DeviceModelInfo(name: "iPhone 11 Pro", ppi: 458, chip: "A13 Bionic", releaseDate: "2019-09-20", minOS: "13", maxOS: nil),
        "iPhone12,5": DeviceModelInfo(name: "iPhone 11 Pro Max", ppi: 458, chip: "A13 Bionic", releaseDate: "2019-09-20", minOS: "13", maxOS: nil),
        // iPhone SE（第 2 代，2020）
        "iPhone12,8": DeviceModelInfo(name: "iPhone SE（第 2 代）", ppi: 326, chip: "A13 Bionic", releaseDate: "2020-04-24", minOS: "13.4.1", maxOS: nil),
        // iPhone 12 全系（2020）
        "iPhone13,2": DeviceModelInfo(name: "iPhone 12", ppi: 460, chip: "A14 Bionic", releaseDate: "2020-10-23", minOS: "14.1", maxOS: nil),
        "iPhone13,1": DeviceModelInfo(name: "iPhone 12 mini", ppi: 476, chip: "A14 Bionic", releaseDate: "2020-11-13", minOS: "14.2", maxOS: nil),
        "iPhone13,3": DeviceModelInfo(name: "iPhone 12 Pro", ppi: 460, chip: "A14 Bionic", releaseDate: "2020-10-23", minOS: "14.1", maxOS: nil),
        "iPhone13,4": DeviceModelInfo(name: "iPhone 12 Pro Max", ppi: 458, chip: "A14 Bionic", releaseDate: "2020-11-13", minOS: "14.2", maxOS: nil),
        // iPhone 13 全系（2021）
        "iPhone14,5": DeviceModelInfo(name: "iPhone 13", ppi: 460, chip: "A15 Bionic", releaseDate: "2021-09-24", minOS: "15", maxOS: nil),
        "iPhone14,4": DeviceModelInfo(name: "iPhone 13 mini", ppi: 476, chip: "A15 Bionic", releaseDate: "2021-09-24", minOS: "15", maxOS: nil),
        "iPhone14,2": DeviceModelInfo(name: "iPhone 13 Pro", ppi: 460, chip: "A15 Bionic", releaseDate: "2021-09-24", minOS: "15", maxOS: nil),
        "iPhone14,3": DeviceModelInfo(name: "iPhone 13 Pro Max", ppi: 458, chip: "A15 Bionic", releaseDate: "2021-09-24", minOS: "15", maxOS: nil),
        // iPhone SE（第 3 代，2022）
        "iPhone14,6": DeviceModelInfo(name: "iPhone SE（第 3 代）", ppi: 326, chip: "A15 Bionic", releaseDate: "2022-03-18", minOS: "15.4", maxOS: nil),
        // iPhone 14 全系（2022）
        "iPhone14,7": DeviceModelInfo(name: "iPhone 14", ppi: 460, chip: "A15 Bionic", releaseDate: "2022-09-16", minOS: "16", maxOS: nil),
        "iPhone14,8": DeviceModelInfo(name: "iPhone 14 Plus", ppi: 458, chip: "A15 Bionic", releaseDate: "2022-10-07", minOS: "16", maxOS: nil),
        "iPhone15,2": DeviceModelInfo(name: "iPhone 14 Pro", ppi: 460, chip: "A16 Bionic", releaseDate: "2022-09-16", minOS: "16", maxOS: nil),
        "iPhone15,3": DeviceModelInfo(name: "iPhone 14 Pro Max", ppi: 460, chip: "A16 Bionic", releaseDate: "2022-09-16", minOS: "16", maxOS: nil),
        // iPhone 15 全系（2023）
        "iPhone15,4": DeviceModelInfo(name: "iPhone 15", ppi: 460, chip: "A16 Bionic", releaseDate: "2023-09-22", minOS: "17.0.2", maxOS: nil),
        "iPhone15,5": DeviceModelInfo(name: "iPhone 15 Plus", ppi: 460, chip: "A16 Bionic", releaseDate: "2023-09-22", minOS: "17.0.2", maxOS: nil),
        "iPhone16,1": DeviceModelInfo(name: "iPhone 15 Pro", ppi: 460, chip: "A17 Pro", releaseDate: "2023-09-22", minOS: "17.0.2", maxOS: nil),
        "iPhone16,2": DeviceModelInfo(name: "iPhone 15 Pro Max", ppi: 460, chip: "A17 Pro", releaseDate: "2023-09-22", minOS: "17.0.2", maxOS: nil),
        // iPhone 16 全系（2024）
        "iPhone17,3": DeviceModelInfo(name: "iPhone 16", ppi: 460, chip: "A18", releaseDate: "2024-09-20", minOS: "18", maxOS: nil),
        "iPhone17,4": DeviceModelInfo(name: "iPhone 16 Plus", ppi: 460, chip: "A18", releaseDate: "2024-09-20", minOS: "18", maxOS: nil),
        "iPhone17,1": DeviceModelInfo(name: "iPhone 16 Pro", ppi: 460, chip: "A18 Pro", releaseDate: "2024-09-20", minOS: "18", maxOS: nil),
        "iPhone17,2": DeviceModelInfo(name: "iPhone 16 Pro Max", ppi: 460, chip: "A18 Pro", releaseDate: "2024-09-20", minOS: "18", maxOS: nil),
        // iPhone 16e（2025）
        "iPhone17,5": DeviceModelInfo(name: "iPhone 16e", ppi: 460, chip: "A18", releaseDate: "2025-02-28", minOS: "18.3.1", maxOS: nil),
        // iPhone 17 全系（2025）
        "iPhone18,3": DeviceModelInfo(name: "iPhone 17", ppi: 460, chip: "A19", releaseDate: "2025-09-19", minOS: "26", maxOS: nil),
        "iPhone18,4": DeviceModelInfo(name: "iPhone Air", ppi: 460, chip: "A19 Pro", releaseDate: "2025-09-19", minOS: "26", maxOS: nil),
        "iPhone18,1": DeviceModelInfo(name: "iPhone 17 Pro", ppi: 460, chip: "A19 Pro", releaseDate: "2025-09-19", minOS: "26", maxOS: nil),
        "iPhone18,2": DeviceModelInfo(name: "iPhone 17 Pro Max", ppi: 460, chip: "A19 Pro", releaseDate: "2025-09-19", minOS: "26", maxOS: nil),
        // iPhone 17e（2026）
        "iPhone18,5": DeviceModelInfo(name: "iPhone 17e", ppi: 460, chip: "A19", releaseDate: "2026-03-11", minOS: "26.3", maxOS: nil),
        // iPhone 18 全系（2026，数据来自 kudit/Device）
        "iPhone19,2": DeviceModelInfo(name: "iPhone 18 Pro", ppi: 460, chip: "A20 Pro", releaseDate: "2026-09-18", minOS: "27", maxOS: nil),
        "iPhone19,3": DeviceModelInfo(name: "iPhone 18 Pro Max", ppi: 460, chip: "A20 Pro", releaseDate: "2026-09-18", minOS: "27", maxOS: nil),
        "iPhone19,7": DeviceModelInfo(name: "iPhone 18 Pro Max", ppi: 460, chip: "A20 Pro", releaseDate: "2026-09-18", minOS: "27", maxOS: nil),
        "iPhone19,4": DeviceModelInfo(name: "iPhone Duo", ppi: 460, chip: "A20 Pro", releaseDate: "2026-10-23", minOS: "27", maxOS: nil)
    ]

    // MARK: - CPU 占用

    /// CPU 占用采样的基线（两次采样算差值），NSLock 保证线程安全
    private static let cpuLock = NSLock()
    private static var previousCPULoad: (idle: UInt64, total: UInt64)?

    /// CPU 占用（host_processor_info，公开 API）
    /// 两次采样算差值；第一次采样只存基线、返回 nil。
    /// 线程安全，可在任意线程调用。
    /// 注意：不要照抄 tobecrazy/Arithmetic 的 getCPUUsage——它返回的是
    /// Double.random 假数据；这里是真的两次采样算出来的。
    private static func cpuUsage() -> Double? {
        cpuLock.lock()
        defer { cpuLock.unlock() }

        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &cpuInfoCount)
        guard result == KERN_SUCCESS, let info = cpuInfo, cpuCount > 0 else { return nil }
        defer {
            let size = vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        // CPU_LOAD_INFO_COUNT 是 C 宏 (sizeof(struct processor_cpu_load_info)/sizeof(integer_t))，
        // Swift 导不进来，这里直接算：每个 CPU 的 tick 数 = 结构体大小 / integer_t 大小（= 4）。
        // processor_cpu_load_info 和 PROCESSOR_CPU_LOAD_INFO 在同一个头文件里，前者能用。
        let perCPU = MemoryLayout<processor_cpu_load_info>.size / MemoryLayout<integer_t>.size
        // V2-C1：host_processor_info 返回的 cpuInfoCount（integer_t 个数）是数组唯一的长度证明，
        // 下标最大到 cpuCount * perCPU - 1，不满足就返回 nil，防 SDK/内核改结构体定义后越界读。
        guard perCPU > 0, Int(cpuInfoCount) >= Int(cpuCount) * perCPU else { return nil }
        var idle: UInt64 = 0
        var total: UInt64 = 0
        for i in 0..<Int(cpuCount) {
            let base = i * perCPU
            // V2-C2：cpu_ticks 在头文件里是 unsigned int，integer_t 是有符号 Int32，
            // 超 Int32.max 会变负再被当成 0；按位转 UInt32 读，无符号解读。
            let userTicks = ticks(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            // 注意：别用 system / nice 当局部变量名——它们是 C 库函数名（system(3)、nice(3)），
            // 编译器在类型推断失败时会被名字干扰，报出误导性的 String 类型错误。
            let systemTicks = ticks(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let niceTicks = ticks(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idleTicks = ticks(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            idle += idleTicks
            total += userTicks + systemTicks + niceTicks + idleTicks
        }

        let current = (idle: idle, total: total)
        defer { previousCPULoad = current }
        guard let prev = previousCPULoad, total > prev.total else { return nil }
        let totalDelta = total - prev.total
        let idleDelta = idle >= prev.idle ? idle - prev.idle : 0
        guard totalDelta > 0 else { return nil }
        return 1.0 - Double(idleDelta) / Double(totalDelta)
    }

    /// tick 计数转 UInt64（V2-C2：入参是无符号 UInt32，超 Int32.max 的 tick
    /// 不会先变负再被截成 0；直接按位解读，值域完整）。
    private static func ticks(_ value: UInt32) -> UInt64 {
        return UInt64(value)
    }

    private static func cpuUsageText() -> String {
        if let usage = cpuUsage() {
            // V2-H5：用 en_US_POSIX locale，小数点恒为 "."，德/法地区也不会产出 "4,06" 式逗号。
            return String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), usage * 100)
        }
        return "未获得数据"
    }

    // MARK: - 运行时间

    /// 运行时间：开机到现在多久了（systemUptime，公开 API）
    /// 格式“X 天 X 小时 X 分 X 秒”，为零的部分省略
    private static func uptimeText() -> String {
        let uptime = ProcessInfo.processInfo.systemUptime
        guard uptime > 0 else { return "未获得数据" }
        let total = Int(uptime)
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if days > 0 {
            return "\(days) 天 \(hours) 小时 \(minutes) 分 \(seconds) 秒"
        }
        if hours > 0 {
            return "\(hours) 小时 \(minutes) 分 \(seconds) 秒"
        }
        if minutes > 0 {
            return "\(minutes) 分 \(seconds) 秒"
        }
        return "\(seconds) 秒"
    }

    // MARK: - 电池

    private static func batterySection() -> InfoSection {
        return InfoSection(title: "电池", items: [
            InfoItem(label: "电量", value: batteryLevelText()),
            InfoItem(label: "充电状态", value: batteryStateText())
        ])
    }

    private static func batteryLevelText() -> String {
        // V2-H1：UIDevice 必须在主线程读，走 mainSync。
        // 电池监控只在 App 启动时设一次（SystemInfoApp.init，主线程），这里不再设置
        // isBatteryMonitoringEnabled（B 路已统一，删掉本处重复设置，只保留读取）。
        let level = mainSync { UIDevice.current.batteryLevel }
        if level < 0 { return "未获得数据" }
        // §六疑似·电量四舍五入：0.995 截断会显示 99%，改成四舍五入。
        return "\(Int((level * 100).rounded()))%"
    }

    private static func batteryStateText() -> String {
        // V2-H1 + B 路：主线程读 batteryState；isBatteryMonitoringEnabled 不再这里设置。
        let state = mainSync { UIDevice.current.batteryState }
        switch state {
        case .charging:
            return "充电中"
        case .full:
            return "已充满"
        case .unplugged:
            return "未充电"
        case .unknown:
            return "未获得数据"
        @unknown default:
            return "未获得数据"
        }
    }

    // MARK: - 存储

    // V2-H8：三行共用同一份 storageValues() 快照（只调一次 resourceValues），
    // “已用 + 可用”与“总容量”不再是三次不同时刻的快照，不会对不上。
    // storageTotalText()/storageUsedText()/storageAvailableText() 保留，供 collectDynamic() 单项刷新用。
    private static func storageSection() -> InfoSection {
        let values = storageValues()
        let totalText: String
        if let total = values.total {
            totalText = formatGB(bytes: Int64(total))
        } else {
            totalText = "未获得数据"
        }
        let usedText: String
        if let total = values.total, let available = values.available, total >= available {
            usedText = formatGB(bytes: Int64(total - available))
        } else {
            usedText = "未获得数据"
        }
        let availableText: String
        if let available = values.available {
            availableText = formatGB(bytes: Int64(available))
        } else {
            availableText = "未获得数据"
        }
        return InfoSection(title: "存储", items: [
            InfoItem(label: "总容量", value: totalText),
            InfoItem(label: "已用", value: usedText),
            InfoItem(label: "可用", value: availableText)
        ])
    }

    /// 一次读出存储总量与可用量（只调一次 resourceValues）
    private static func storageValues() -> (total: Int?, available: Int?) {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        let values = try? rootURL.resourceValues(forKeys: keys)
        return (values?.volumeTotalCapacity, values?.volumeAvailableCapacity)
    }

    private static func storageTotalText() -> String {
        guard let total = storageValues().total else { return "未获得数据" }
        return formatGB(bytes: Int64(total))
    }

    private static func storageUsedText() -> String {
        let values = storageValues()
        guard let total = values.total, let available = values.available, total >= available else { return "未获得数据" }
        return formatGB(bytes: Int64(total - available))
    }

    private static func storageAvailableText() -> String {
        guard let available = storageValues().available else { return "未获得数据" }
        return formatGB(bytes: Int64(available))
    }

    /// 字节数换算成 GB（存储按十进制 1 GB = 1,000,000,000 字节），保留一位小数
    /// V2-H5：en_US_POSIX locale，小数点恒为 "."。
    private static func formatGB(bytes: Int64) -> String {
        return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), Double(bytes) / 1_000_000_000.0)
    }

    // MARK: - 内存

    private static func memorySection() -> InfoSection {
        let total = ProcessInfo.processInfo.physicalMemory
        let totalText = total > 0 ? formatGiB(bytes: total) : "未获得数据"
        return InfoSection(title: "内存", items: [
            InfoItem(label: "总内存", value: totalText),
            InfoItem(label: "可用内存", value: freeMemoryText())
        ])
    }

    /// 字节数换算成 GB（内存按二进制 1 GiB = 1,073,741,824 字节），保留一位小数
    /// V2-H5：en_US_POSIX locale，小数点恒为 "."。
    private static func formatGiB(bytes: UInt64) -> String {
        return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), Double(bytes) / 1_073_741_824.0)
    }

    private static func freeMemoryText() -> String {
        guard let free = freeMemory() else { return "未获得数据" }
        return formatGiB(bytes: free)
    }

    /// 可用内存 = 空闲页 + 非活跃页 + 推测性读入页（host_statistics，公开 API）。
    /// V2-H7：口径与 dx2MemoryPressureText 统一成 free + inactive + speculative
    ///（可回收的推测性页也算可用，与“活动监视器”式口径一致；purgeable 未计入，
    /// 两处口径一致即可）。35%/15% 压力阈值仍是“估算”，见 MemoryStorage.swift。
    private static func freeMemory() -> UInt64? {
        var info = vm_statistics_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_VM_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        guard pageSize > 0 else { return nil }
        let free = UInt64(info.free_count) * UInt64(pageSize)
        let inactive = UInt64(info.inactive_count) * UInt64(pageSize)
        let speculative = UInt64(info.speculative_count) * UInt64(pageSize)
        return free + inactive + speculative
    }

    // MARK: - 网络

    private static func networkSection() -> InfoSection {
        return InfoSection(title: "网络", items: [
            InfoItem(label: "连接类型", value: NetworkMonitor.shared.currentType()),
            InfoItem(label: "IP 地址", value: ipAddress()),
            InfoItem(label: "实时速度", value: networkSpeedText())
            // “运营商”由 extraNetworkItems 提供（尝试 CTCarrier，拿不到显示“未获得数据”），这里不再重复写
        ])
    }

    /// 本机 IP 地址（getifaddrs，公开 C API），优先返回 IPv4。
    /// 优先取 Wi-Fi 接口 en0 的 IPv4（F4）：原先取全部接口第一个 IPv4，
    /// 开着 VPN 或用蜂窝时，第一个可能是 utun/pdp_ip0 的地址，不是 Wi-Fi 地址。
    /// en0 没有 IPv4 时再回落到第一个非回环 IPv4；都没有 →“未获得数据”。
    private static func ipAddress() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "未获得数据"
        }
        defer { freeifaddrs(ifaddr) }

        var ipv4: String?
        var ipv6: String?
        var en0IPv4: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let name = String(cString: interface.ifa_name)
            // 跳过回环接口
            if name != "lo0", let addr = interface.ifa_addr {
                let family = addr.pointee.sa_family
                if family == UInt8(AF_INET) || family == UInt8(AF_INET6) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil, 0,
                        NI_NUMERICHOST
                    )
                    if result == 0 {
                        let ip = String(cString: hostname)
                        if family == UInt8(AF_INET) {
                            if name == "en0", en0IPv4 == nil {
                                en0IPv4 = ip
                            } else if ipv4 == nil {
                                ipv4 = ip
                            }
                        } else if family == UInt8(AF_INET6), ipv6 == nil {
                            ipv6 = ip
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        if let en0 = en0IPv4 { return en0 }
        if let v4 = ipv4 { return v4 }
        if let v6 = ipv6 { return v6 }
        return "未获得数据"
    }

    // MARK: - 网络实时速度

    /// 网络字节计数的采样基线（两次采样算差值），NSLock 保证线程安全
    private static let netSpeedLock = NSLock()
    private static var previousNetBytes: (rx: UInt64, tx: UInt64, time: Date)?

    /// 当前各接口收发字节总数（getifaddrs 的 ifa_data -> if_data，公开 C API）。
    /// 跳过回环接口 lo0（F4）：本机回环流量（比如 App 内进程间走回环的流量）
    /// 会虚增下行/上行速度。
    /// V2-F1：getifaddrs 按（接口 × 地址族）返回链表，en0 的 IPv4/IPv6/AF_LINK
    /// 三条记录指向同一个 if_data；用 Set 按接口名去重，同一接口只加一次。
    private static func networkBytes() -> (rx: UInt64, tx: UInt64)? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return nil
        }
        defer { freeifaddrs(ifaddr) }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var seenInterfaces = Set<String>()
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let name = String(cString: interface.ifa_name)
            // 跳过回环接口 lo0；同一接口只算一次 ifa_data
            if name != "lo0", !seenInterfaces.contains(name), let data = interface.ifa_data {
                seenInterfaces.insert(name)
                let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                rx += UInt64(ifData.ifi_ibytes)
                tx += UInt64(ifData.ifi_obytes)
            }
            ptr = interface.ifa_next
        }
        return (rx, tx)
    }

    /// 网络实时速度（字节/秒），两次采样算差值；
    /// 第一次采样只存基线、返回 nil（collectAll 会先采一次基线、等 0.2 秒再采一次，
    /// 所以第一次打开就能显示速度）。
    /// 计数器回绕时该次按 0 处理，不显示负值。
    private static func networkSpeed() -> (down: Double, up: Double)? {
        netSpeedLock.lock()
        defer { netSpeedLock.unlock() }

        guard let current = networkBytes() else { return nil }
        let now = Date()
        defer { previousNetBytes = (current.rx, current.tx, now) }
        guard let prev = previousNetBytes else { return nil }
        let dt = now.timeIntervalSince(prev.time)
        guard dt > 0.05 else { return nil }
        let down = prev.rx <= current.rx ? Double(current.rx - prev.rx) / dt : 0
        let up = prev.tx <= current.tx ? Double(current.tx - prev.tx) / dt : 0
        return (down, up)
    }

    /// 网络实时速度文本，格式“下行 X KB/s · 上行 X KB/s”，超 1 MB/s 显示 MB/s
    private static func networkSpeedText() -> String {
        guard let speed = networkSpeed() else { return "未获得数据" }
        return "下行 \(formatSpeed(speed.down)) · 上行 \(formatSpeed(speed.up))"
    }

    /// 字节/秒换算成 KB/s 或 MB/s，MB/s 保留一位小数
    /// V2-H5：en_US_POSIX locale，小数点恒为 "."。
    private static func formatSpeed(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_000_000 {
            return String(format: "%.1f MB/s", locale: Locale(identifier: "en_US_POSIX"), bytesPerSecond / 1_000_000)
        }
        return String(format: "%.0f KB/s", locale: Locale(identifier: "en_US_POSIX"), bytesPerSecond / 1_000)
    }

    // MARK: - 屏幕

    private static func screenSection() -> InfoSection {
        // V2-H1：UIScreen.main 必须在主线程读（collectAll 在后台线程跑），
        // bounds/scale/nativeBounds 一次性在主线程取好再进后台算。
        let screenValues = mainSync {
            let screen = UIScreen.main
            return (bounds: screen.bounds, scale: screen.scale, nativeBounds: screen.nativeBounds)
        }
        let bounds = screenValues.bounds
        let scale = screenValues.scale
        let widthPt = bounds.width
        let heightPt = bounds.height
        // 物理像素直接读 nativeBounds（真机像素），不用 bounds × scale：
        // 工程原来没有启动屏（UILaunchScreen），App 会跑在兼容模式，
        // bounds 是兼容尺寸，算出来的像素数就不是真机分辨率。
        // nativeBounds 不受兼容模式影响，永远是屏幕真实像素。
        let native = screenValues.nativeBounds
        let widthPx = Int(native.width)
        let heightPx = Int(native.height)

        // V2-H5：en_US_POSIX locale，小数点恒为 "."。
        let sizeText = String(format: "%.0f × %.0f pt", locale: Locale(identifier: "en_US_POSIX"), widthPt, heightPt)
        let resolutionText = "\(widthPx) × \(heightPx) px"
        let scaleText = String(format: "%.1f×", locale: Locale(identifier: "en_US_POSIX"), scale)

        let machine = machineIdentifier()
        let ppiText: String
        if let ppi = modelTable[machine]?.ppi {
            ppiText = "\(ppi) PPI"
        } else {
            ppiText = "未获得数据"
        }

        return InfoSection(title: "屏幕", items: [
            InfoItem(label: "尺寸", value: sizeText),
            InfoItem(label: "分辨率", value: resolutionText),
            InfoItem(label: "缩放比例", value: scaleText),
            InfoItem(label: "PPI", value: ppiText)
        ])
    }
}

// MARK: - 持久的网络状态监听

/// 只建一次的 NWPathMonitor，避免每次刷新都新建监听器。
/// 回调在启动后很快到达；首次调用 currentType 最多等 2 秒，之后直接读缓存。
/// 做法参考 tobecrazy/Arithmetic 的实时刷新思路（静态值只读一次、动态值定时刷），
/// 但 Arithmetic 的网络检测是每次新建 Reachability，这里改成持久监听，更适合 2 秒定时刷新。
private final class NetworkMonitor {
    static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.suzuki.systeminfo.network")
    private var cachedType: String?
    private let firstUpdate = DispatchSemaphore(value: 0)
    private var signaled = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let type: String
            if path.status == .satisfied {
                if path.usesInterfaceType(.wifi) {
                    type = "Wi-Fi"
                } else if path.usesInterfaceType(.cellular) {
                    type = "蜂窝数据"
                } else if path.usesInterfaceType(.wiredEthernet) {
                    type = "有线网络"
                } else {
                    type = "已连接"
                }
            } else {
                type = "无连接"
            }
            self.queue.async {
                self.cachedType = type
                if !self.signaled {
                    self.signaled = true
                    self.firstUpdate.signal()
                }
            }
        }
        monitor.start(queue: queue)
    }

    /// 当前连接类型；首次调用最多等 2 秒，之后直接返回缓存
    /// 注意：只在后台线程调用（首次可能阻塞最多 2 秒）
    func currentType() -> String {
        if queue.sync(execute: { cachedType }) == nil {
            _ = firstUpdate.wait(timeout: .now() + 2.0)
        }
        return queue.sync { cachedType ?? "未获得数据" }
    }

    /// 不等待，直接返回当前缓存（定时刷新用）
    func cachedTypeNow() -> String {
        queue.sync { cachedType ?? "未获得数据" }
    }
}
