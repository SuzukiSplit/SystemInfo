import UIKit
import AVFoundation
import CoreBluetooth
import CoreMotion
import Darwin

// MARK: - DeviceInfo 扩展：屏幕追加项、传感器、CPU、音频、蓝牙
//
// 只用 iOS 16 能用的公开 API。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、但能用 →“未获得数据”；
// “不可用”只留给真正没有这项能力/接口的情况（如设备没这硬件、没有公开 API）。
// 本文件自带全部辅助函数（dx4 前缀），不依赖 DeviceInfo.swift 里的 private 辅助函数。

extension DeviceInfo {

    // MARK: - 屏幕（追加到现有“屏幕”分组末尾）

    /// 屏幕追加 4 项：亮度 / 刷新率 / HDR / 色彩空间。
    static func extraScreenItems() -> [InfoItem] {
        return [
            InfoItem(label: "亮度", value: dx4BrightnessText()),
            InfoItem(label: "刷新率", value: dx4RefreshRateText()),
            InfoItem(label: "HDR", value: dx4HDRText()),
            InfoItem(label: "色彩空间", value: dx4ColorGamutText())
        ]
    }

    // MARK: - 传感器

    /// 传感器分组 6 项：加速度 / 陀螺仪 / 磁力计 / 气压 / 相对海拔 / 环境光。
    /// 前 5 项读 dx4SensorMonitor 单例缓存；环境光没有公开 API，设备也无此能力，固定“不可用”。
    static func sensorSection() -> InfoSection {
        let monitor = dx4SensorMonitor.shared
        return InfoSection(title: "传感器", items: [
            InfoItem(label: "加速度", value: monitor.dx4AccelerationText()),
            InfoItem(label: "陀螺仪", value: monitor.dx4RotationRateText()),
            InfoItem(label: "磁力计", value: monitor.dx4MagneticFieldText()),
            InfoItem(label: "气压", value: monitor.dx4PressureText()),
            InfoItem(label: "相对海拔", value: monitor.dx4RelativeAltitudeText()),
            // 环境光：没有公开 API 能读环境光传感器，固定显示“不可用”。
            InfoItem(label: "环境光", value: "不可用")
        ])
    }

    // MARK: - CPU

    /// CPU 分组 3 项：架构 / 频率 / 温度。
    /// 频率和温度没有公开 API，固定“不可用”。
    static func cpuSection() -> InfoSection {
        return InfoSection(title: "CPU", items: [
            InfoItem(label: "架构", value: dx4CPUArchitectureText()),
            // CPU 频率：要私有 API 才能读，固定显示“不可用”。
            InfoItem(label: "频率", value: "不可用"),
            // CPU 温度：要私有 API 才能读，固定显示“不可用”。
            InfoItem(label: "温度", value: "不可用")
        ])
    }

    // MARK: - 音频

    /// 音频分组 3 项：当前音量 / 输出路由 / 静音状态。
    /// 静音状态没有公开 API，固定“不可用”。
    static func audioSection() -> InfoSection {
        return InfoSection(title: "音频", items: [
            InfoItem(label: "当前音量", value: dx4AudioVolumeText()),
            InfoItem(label: "输出路由", value: dx4AudioOutputText()),
            // 静音状态：没有公开 API 能读静音键状态，固定显示“不可用”。
            InfoItem(label: "静音状态", value: "不可用")
        ])
    }

    // MARK: - 蓝牙

    /// 蓝牙分组 2 项：开关状态 / 已连接设备数。
    /// 已连接设备数不扫描无法枚举，这次没拿到数据，显示“未获得数据”。
    static func bluetoothSection() -> InfoSection {
        return InfoSection(title: "蓝牙", items: [
            InfoItem(label: "开关状态", value: dx4BluetoothStateText()),
            // 已连接设备数：不扫描无法枚举已连接设备，显示“未获得数据”。
            InfoItem(label: "已连接设备数", value: "未获得数据")
        ])
    }

    // MARK: - 传感器与媒体动态值（2 秒定时刷新用）

    /// 动态值 8 个，与上面各条的静态标签一字不差，读取逻辑也完全相同。
    /// section 固定为静态项所在的分组标题。
    /// 蓝牙开关状态也在里面（F1）：CBCentralManager 首次读 state 恒为 .unknown，
    /// 只有靠动态刷新才能在用户授权后读到真实值；相对海拔也在里面（F3）。
    static func sensorsMediaDynamicValues() -> [DynamicValue] {
        let monitor = dx4SensorMonitor.shared
        return [
            DynamicValue(section: "屏幕", label: "亮度", value: dx4BrightnessText()),
            DynamicValue(section: "音频", label: "当前音量", value: dx4AudioVolumeText()),
            DynamicValue(section: "传感器", label: "加速度", value: monitor.dx4AccelerationText()),
            DynamicValue(section: "传感器", label: "陀螺仪", value: monitor.dx4RotationRateText()),
            DynamicValue(section: "传感器", label: "磁力计", value: monitor.dx4MagneticFieldText()),
            DynamicValue(section: "传感器", label: "气压", value: monitor.dx4PressureText()),
            DynamicValue(section: "传感器", label: "相对海拔", value: monitor.dx4RelativeAltitudeText()),
            DynamicValue(section: "蓝牙", label: "开关状态", value: dx4BluetoothStateText())
        ]
    }

    // MARK: - 辅助函数（本文件自带，dx4 前缀）

    /// 屏幕亮度文本，如“75%”。UIScreen 必须在主线程读（V2-H1）。
    private static func dx4BrightnessText() -> String {
        let brightness = mainSync { UIScreen.main.brightness }
        guard brightness >= 0 else { return "未获得数据" }
        return String(format: "%.0f%%", brightness * 100)
    }

    /// 屏幕刷新率文本，如“120 Hz”。UIScreen 必须在主线程读（V2-H1）。
    private static func dx4RefreshRateText() -> String {
        let fps = mainSync { UIScreen.main.maximumFramesPerSecond }
        guard fps > 0 else { return "未获得数据" }
        return "\(fps) Hz"
    }

    /// HDR 文本：potentialEDRHeadroom > 1.0 表示支持 HDR（iOS 16 可用）。UIScreen 必须在主线程读（V2-H1）。
    private static func dx4HDRText() -> String {
        let headroom = mainSync { UIScreen.main.potentialEDRHeadroom }
        return headroom > 1.0 ? "支持" : "不支持"
    }

    /// 色彩空间文本：P3 →“P3 广色域”，sRGB →“sRGB”，其他 →“未获得数据”。UIScreen 必须在主线程读（V2-H1）。
    private static func dx4ColorGamutText() -> String {
        let gamut = mainSync { UIScreen.main.traitCollection.displayGamut }
        switch gamut {
        case .P3:
            return "P3 广色域"
        case .SRGB:
            return "sRGB"
        default:
            return "未获得数据"
        }
    }

    /// sysctl 读一个 Int32 值，失败返回 nil。
    private static func dx4SysctlInt32(name: UnsafePointer<CChar>) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    /// CPU 架构文本：hw.cputype 为 0x0100000C 是 arm64，
    /// 再读 hw.cpusubtype，子类型 2 是 arm64e；读不到返回“未获得数据”。
    private static func dx4CPUArchitectureText() -> String {
        guard let cpuType = dx4SysctlInt32(name: "hw.cputype") else { return "未获得数据" }
        // 0x0100000C = CPU_TYPE_ARM64
        guard cpuType == 0x0100000C else { return "未获得数据" }
        // 子类型 2 = CPU_SUBTYPE_ARM64E
        if let cpuSubtype = dx4SysctlInt32(name: "hw.cpusubtype"), cpuSubtype == 2 {
            return "arm64e"
        }
        return "arm64"
    }

    /// 当前音量文本，如“50%”。
    private static func dx4AudioVolumeText() -> String {
        let volume = AVAudioSession.sharedInstance().outputVolume
        guard volume >= 0 else { return "未获得数据" }
        return String(format: "%.0f%%", volume * 100)
    }

    /// 输出路由文本：多个输出用“、”拼起来；没有输出返回“未获得数据”。
    private static func dx4AudioOutputText() -> String {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty else { return "未获得数据" }
        let names = outputs.map { dx4AudioPortName($0.portType) }
        return names.joined(separator: "、")
    }

    /// 音频输出端口类型映射成中文；不在映射表里的显示原值。
    private static func dx4AudioPortName(_ port: AVAudioSession.Port) -> String {
        switch port {
        case .builtInSpeaker:
            return "扬声器"
        case .headphones:
            return "有线耳机"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            return "蓝牙"
        case .airPlay:
            return "AirPlay"
        case .builtInReceiver:
            return "听筒"
        case .HDMI:
            return "HDMI"
        case .carAudio:
            return "车载"
        default:
            return port.rawValue
        }
    }

    /// 蓝牙开关状态文本。
    /// 先真的创建 CBCentralManager：iOS 13+ 上创建就会触发系统蓝牙权限弹窗，
    /// 用户在弹窗里授权后，state 才能读到真实值。原先只查
    /// CBCentralManager.authorization、不创建 manager，弹窗永远不会出现。
    /// 弹窗后：拒绝/受限 →“没有权限”；还没回答 →“未获得数据”（2 秒动态刷新再读）；
    /// 授权后读 state：开/关/重置中；设备真没蓝牙硬件 →“不可用”。
    private static func dx4BluetoothStateText() -> String {
        // 创建 manager 即触发系统权限弹窗（Info.plist 里已有 NSBluetoothAlwaysUsageDescription）。
        dx4BluetoothManager.shared.dx4EnsureCreated()
        switch CBCentralManager.authorization {
        case .denied, .restricted:
            return "没有权限"
        case .notDetermined:
            return "未获得数据"
        case .allowedAlways:
            return dx4BluetoothManager.shared.dx4StateText()
        @unknown default:
            return "未获得数据"
        }
    }
}

// MARK: - 蓝牙状态读取（懒初始化的 CBCentralManager 持有者）

/// 只持有一个 CBCentralManager，第一次需要读 state 时才创建；
/// 实例常驻，下次再读 state 时能读到更新后的真实状态，而不是每次都读到 .unknown。
/// 注意：创建 CBCentralManager 就会触发系统蓝牙权限弹窗（iOS 13+），
/// 所以不要只查 authorization 而不创建——那样弹窗永远不会出现。
private final class dx4BluetoothManager {
    static let shared = dx4BluetoothManager()

    // 创建时即建好：static let shared 的初始化本身线程安全，
    // lazy var 没有同步保护，并发首次访问会建出两个 CBCentralManager（H13）。
    private let centralManager = CBCentralManager()

    private init() {}

    /// 确保 CBCentralManager 已创建（创建即触发系统蓝牙权限弹窗）。
    func dx4EnsureCreated() {
        _ = centralManager
    }

    func dx4StateText() -> String {
        switch centralManager.state {
        case .poweredOn:
            return "开"
        case .poweredOff:
            return "关"
        case .resetting:
            return "重置中"
        case .unsupported:
            return "不可用"
        case .unauthorized:
            return "没有权限"
        case .unknown:
            return "未获得数据"
        @unknown default:
            return "未获得数据"
        }
    }
}

// MARK: - 传感器单例缓存

/// 传感器读数缓存：内部持有一个 CMMotionManager 和一个 CMAltimeter，
/// 第一次被读时才启动；各传感器 0.5 秒间隔，后台队列回调；
/// 每次回调把最新值写进缓存（NSLock 保护）。
/// 记“最后读取时间”：实时刷新开着时持续采集，关掉/进后台 5 秒后停，
/// 下次再被读时重新启动（H12：默认开的 2 秒定时器每 2 秒读一次，
/// 5 秒闲置停表在前台永远不成立，别再宣称“超过 5 秒没人读就停掉（省电）”）。
/// 启动前先判断各传感器是否可用，不可用就不启动、对应项保持“未获得数据”。
/// 注意：读 CoreMotion 必须配 NSMotionUsageDescription（Info.plist 里已有），
/// 缺了会被 TCC 直接杀进程（2026-11-29 真机已崩过一次）；启动更新会触发
/// 系统运动权限弹窗，用户拒绝后回调永远不会来，对应项显示“没有权限”。
/// 启动/停止全在 stateQueue 串行队列里串行化（H1），不跨线程交错。
private final class dx4SensorMonitor {
    static let shared = dx4SensorMonitor()

    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let lock = NSLock()
    private let stopQueue = DispatchQueue(label: "com.suzuki.systeminfo.dx4SensorStop")
    /// 启动/停止的状态串行队列：dx4NoteRead 里启动、dx4StopIfIdle 里停止，
    /// 都在这条队列上串行执行，不会两线程同时看到 isRunning == false 而重复启动，
    /// 也不会启动与停止交错（H1）。
    private let stateQueue = DispatchQueue(label: "com.suzuki.systeminfo.dx4SensorState")

    private var cachedAcceleration: CMAcceleration?
    private var cachedRotationRate: CMRotationRate?
    private var cachedMagneticField: CMMagneticField?
    private var cachedPressureKPa: Double?
    private var cachedRelativeAltitude: Double?

    private var lastReadTime = Date.distantPast
    private var isRunning = false
    private var stopWorkItem: DispatchWorkItem?

    private init() {}

    // MARK: - 对外读取（每次读取都先记时间、确保已启动）

    /// 加速度文本，如“x=0.01 y=0.02 z=-0.98 m/s²”。
    /// 缓存空时：先看是不是权限被拒（→“没有权限”），否则是“还没拿到数据”（→“未获得数据”）。
    func dx4AccelerationText() -> String {
        dx4NoteRead()
        dx4PrimeFromLive()
        let cached: CMAcceleration?
        lock.lock()
        cached = cachedAcceleration
        lock.unlock()
        if let acceleration = cached {
            return String(format: "x=%.2f y=%.2f z=%.2f m/s²",
                          acceleration.x, acceleration.y, acceleration.z)
        }
        if Self.dx4MotionDenied() { return "没有权限" }
        return "未获得数据"
    }

    /// 陀螺仪文本，如“x=0.00 y=0.00 z=0.01 rad/s”；无缓存时同上。
    func dx4RotationRateText() -> String {
        dx4NoteRead()
        dx4PrimeFromLive()
        let cached: CMRotationRate?
        lock.lock()
        cached = cachedRotationRate
        lock.unlock()
        if let rotationRate = cached {
            return String(format: "x=%.2f y=%.2f z=%.2f rad/s",
                          rotationRate.x, rotationRate.y, rotationRate.z)
        }
        if Self.dx4MotionDenied() { return "没有权限" }
        return "未获得数据"
    }

    /// 磁力计文本，如“x=12.3 y=-45.6 z=20.1 μT”；无缓存时同上。
    func dx4MagneticFieldText() -> String {
        dx4NoteRead()
        dx4PrimeFromLive()
        let cached: CMMagneticField?
        lock.lock()
        cached = cachedMagneticField
        lock.unlock()
        if let magneticField = cached {
            return String(format: "x=%.1f y=%.1f z=%.1f μT",
                          magneticField.x, magneticField.y, magneticField.z)
        }
        if Self.dx4MotionDenied() { return "没有权限" }
        return "未获得数据"
    }

    /// 气压文本：CMAltimeter 给的是 kPa，×10 换算成 hPa，如“1013.2 hPa”；无缓存时同上。
    func dx4PressureText() -> String {
        dx4NoteRead()
        let cached: Double?
        lock.lock()
        cached = cachedPressureKPa
        lock.unlock()
        if let pressureKPa = cached {
            return String(format: "%.1f hPa", pressureKPa * 10)
        }
        if Self.dx4MotionDenied() { return "没有权限" }
        return "未获得数据"
    }

    /// 相对海拔文本：CMAltimeter 给的是相对海拔（米），如“+1.2 m”；无缓存时同上。
    func dx4RelativeAltitudeText() -> String {
        dx4NoteRead()
        let cached: Double?
        lock.lock()
        cached = cachedRelativeAltitude
        lock.unlock()
        if let relativeAltitude = cached {
            return String(format: "%+.1f m", relativeAltitude)
        }
        if Self.dx4MotionDenied() { return "没有权限" }
        return "未获得数据"
    }

    /// 运动权限是否被拒：CMMotionActivityManager 的授权状态与 CMMotionManager
    /// 共用同一个“运动与健身”系统开关（kTCCServiceMotion），用户在启动
    /// CMMotionManager 更新时弹出的弹窗里拒绝后，这里就是 .denied。
    /// 注意：只在缓存为空时查这个——缓存里已有数据就直接显示数据，
    /// 不会被误判；查不到权限状态时按“没被拒”处理，显示“未获得数据”。
    private static func dx4MotionDenied() -> Bool {
        let status = CMMotionActivityManager.authorizationStatus()
        return status == .denied || status == .restricted
    }

    /// 把 CMMotionManager 当前已有的最新读数（若有）同步进缓存。
    /// 刚启动时第一次回调还没到，accelerometerData 等是 nil；但只要更新
    /// 已跑起来，这里就能拿到最新值，不用等 2 秒定时器（F2）。
    /// CMAltimeter 没有同步取最新值的接口，气压/海拔只能等回调。
    private func dx4PrimeFromLive() {
        lock.lock()
        defer { lock.unlock() }
        if cachedAcceleration == nil, let a = motionManager.accelerometerData?.acceleration {
            cachedAcceleration = a
        }
        if cachedRotationRate == nil, let r = motionManager.gyroData?.rotationRate {
            cachedRotationRate = r
        }
        if cachedMagneticField == nil, let m = motionManager.magnetometerData?.magneticField {
            cachedMagneticField = m
        }
    }

    // MARK: - 启动 / 停止

    /// 记一次读取时间；没在跑就启动；并重新安排 5 秒后的停表检查。
    /// 启动判断 + 启动本身都在 stateQueue 上串行执行（H1）：两线程同时
    /// 进入也不会都看到 isRunning == false 而重复启动。
    private func dx4NoteRead() {
        stateQueue.sync {
            lastReadTime = Date()
            if !isRunning {
                isRunning = dx4StartUpdates()
            }
        }
        dx4ScheduleStop()
    }

    /// 启动各传感器：启动前先判断是否可用，不可用就不启动。
    /// 返回是否至少启动了一个传感器。
    private func dx4StartUpdates() -> Bool {
        var started = false

        if motionManager.isAccelerometerAvailable {
            motionManager.accelerometerUpdateInterval = 0.5
            motionManager.startAccelerometerUpdates(to: OperationQueue()) { [weak self] data, _ in
                guard let self, let data else { return }
                self.lock.lock()
                self.cachedAcceleration = data.acceleration
                self.lock.unlock()
            }
            started = true
        }

        if motionManager.isGyroAvailable {
            motionManager.gyroUpdateInterval = 0.5
            motionManager.startGyroUpdates(to: OperationQueue()) { [weak self] data, _ in
                guard let self, let data else { return }
                self.lock.lock()
                self.cachedRotationRate = data.rotationRate
                self.lock.unlock()
            }
            started = true
        }

        if motionManager.isMagnetometerAvailable {
            motionManager.magnetometerUpdateInterval = 0.5
            motionManager.startMagnetometerUpdates(to: OperationQueue()) { [weak self] data, _ in
                guard let self, let data else { return }
                self.lock.lock()
                self.cachedMagneticField = data.magneticField
                self.lock.unlock()
            }
            started = true
        }

        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: OperationQueue()) { [weak self] data, _ in
                guard let self, let data else { return }
                self.lock.lock()
                self.cachedPressureKPa = data.pressure.doubleValue
                self.cachedRelativeAltitude = data.relativeAltitude.doubleValue
                self.lock.unlock()
            }
            started = true
        }

        return started
    }

    /// 停掉全部更新。
    private func dx4StopUpdates() {
        motionManager.stopAccelerometerUpdates()
        motionManager.stopGyroUpdates()
        motionManager.stopMagnetometerUpdates()
        altimeter.stopRelativeAltitudeUpdates()
    }

    /// 安排 5 秒后检查一次：如果这 5 秒内没人读，就停掉全部更新。
    /// 每次读取都会取消上一次的安排、重新安排，所以连续读取期间不会停。
    private func dx4ScheduleStop() {
        lock.lock()
        stopWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.dx4StopIfIdle()
        }
        stopWorkItem = workItem
        lock.unlock()
        stopQueue.asyncAfter(deadline: .now() + 5.0, execute: workItem)
    }

    /// 5 秒到期时的检查：最后读取时间距今 ≥ 5 秒才停。
    /// 判断 + 停止都在 stateQueue 上串行执行（H1），不会和启动交错，
    /// 不会出现 isRunning == true 但传感器已被停掉的情况。
    private func dx4StopIfIdle() {
        stateQueue.sync {
            if isRunning && Date().timeIntervalSince(lastReadTime) >= 5.0 {
                isRunning = false
                dx4StopUpdates()
            }
        }
    }
}
