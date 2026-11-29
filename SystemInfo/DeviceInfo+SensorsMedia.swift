import UIKit
import AVFoundation
import CoreBluetooth
import CoreMotion
import Darwin

// MARK: - DeviceInfo 扩展：屏幕追加项、传感器、CPU、音频、蓝牙
//
// 只用 iOS 16 能用的公开 API。拿不到的项一律返回“不可用”，绝不崩溃、绝不编假数据。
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
    /// 前 5 项读 dx4SensorMonitor 单例缓存；环境光没有公开 API，固定“不可用”。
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
    /// 已连接设备数不扫描无法枚举，固定“不可用”。
    static func bluetoothSection() -> InfoSection {
        return InfoSection(title: "蓝牙", items: [
            InfoItem(label: "开关状态", value: dx4BluetoothStateText()),
            // 已连接设备数：不扫描无法枚举已连接设备，固定显示“不可用”。
            InfoItem(label: "已连接设备数", value: "不可用")
        ])
    }

    // MARK: - 传感器与媒体动态值（2 秒定时刷新用）

    /// 动态值 6 个，与上面各条的静态标签一字不差，读取逻辑也完全相同。
    /// section 固定为静态项所在的分组标题。
    static func sensorsMediaDynamicValues() -> [DynamicValue] {
        let monitor = dx4SensorMonitor.shared
        return [
            DynamicValue(section: "屏幕", label: "亮度", value: dx4BrightnessText()),
            DynamicValue(section: "音频", label: "当前音量", value: dx4AudioVolumeText()),
            DynamicValue(section: "传感器", label: "加速度", value: monitor.dx4AccelerationText()),
            DynamicValue(section: "传感器", label: "陀螺仪", value: monitor.dx4RotationRateText()),
            DynamicValue(section: "传感器", label: "磁力计", value: monitor.dx4MagneticFieldText()),
            DynamicValue(section: "传感器", label: "气压", value: monitor.dx4PressureText())
        ]
    }

    // MARK: - 辅助函数（本文件自带，dx4 前缀）

    /// 屏幕亮度文本，如“75%”。
    private static func dx4BrightnessText() -> String {
        let brightness = UIScreen.main.brightness
        guard brightness >= 0 else { return "不可用" }
        return String(format: "%.0f%%", brightness * 100)
    }

    /// 屏幕刷新率文本，如“120 Hz”。
    private static func dx4RefreshRateText() -> String {
        let fps = UIScreen.main.maximumFramesPerSecond
        guard fps > 0 else { return "不可用" }
        return "\(fps) Hz"
    }

    /// HDR 文本：potentialEDRHeadroom > 1.0 表示支持 HDR（iOS 16 可用）。
    private static func dx4HDRText() -> String {
        return UIScreen.main.potentialEDRHeadroom > 1.0 ? "支持" : "不支持"
    }

    /// 色彩空间文本：P3 →“P3 广色域”，sRGB →“sRGB”，其他 →“不可用”。
    private static func dx4ColorGamutText() -> String {
        switch UIScreen.main.traitCollection.displayGamut {
        case .P3:
            return "P3 广色域"
        case .SRGB:
            return "sRGB"
        default:
            return "不可用"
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
    /// 再读 hw.cpusubtype，子类型 2 是 arm64e；读不到返回“不可用”。
    private static func dx4CPUArchitectureText() -> String {
        guard let cpuType = dx4SysctlInt32(name: "hw.cputype") else { return "不可用" }
        // 0x0100000C = CPU_TYPE_ARM64
        guard cpuType == 0x0100000C else { return "不可用" }
        // 子类型 2 = CPU_SUBTYPE_ARM64E
        if let cpuSubtype = dx4SysctlInt32(name: "hw.cpusubtype"), cpuSubtype == 2 {
            return "arm64e"
        }
        return "arm64"
    }

    /// 当前音量文本，如“50%”。
    private static func dx4AudioVolumeText() -> String {
        let volume = AVAudioSession.sharedInstance().outputVolume
        guard volume >= 0 else { return "不可用" }
        return String(format: "%.0f%%", volume * 100)
    }

    /// 输出路由文本：多个输出用“、”拼起来；没有输出返回“不可用”。
    private static func dx4AudioOutputText() -> String {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard !outputs.isEmpty else { return "不可用" }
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
    /// 先读 CBCentralManager.authorization（类属性，读它不会弹窗）：
    /// 未授权 / 未决定都返回“需要授权”，不初始化 CBCentralManager，不触发系统授权弹窗；
    /// 只有 .allowedAlways 时才懒初始化 CBCentralManager 读 state。
    private static func dx4BluetoothStateText() -> String {
        switch CBCentralManager.authorization {
        case .denied, .restricted:
            return "需要授权"
        case .notDetermined:
            return "需要授权"
        case .allowedAlways:
            return dx4BluetoothManager.shared.dx4StateText()
        @unknown default:
            return "不可用"
        }
    }
}

// MARK: - 蓝牙状态读取（懒初始化的 CBCentralManager 持有者）

/// 只持有一个 CBCentralManager，第一次需要读 state 时才创建；
/// 实例常驻，下次再读 state 时能读到更新后的真实状态，而不是每次都读到 .unknown。
private final class dx4BluetoothManager {
    static let shared = dx4BluetoothManager()

    private lazy var centralManager = CBCentralManager()

    private init() {}

    func dx4StateText() -> String {
        switch centralManager.state {
        case .poweredOn:
            return "开"
        case .poweredOff:
            return "关"
        case .resetting:
            return "重置中"
        case .unsupported:
            return "不支持"
        case .unauthorized:
            return "未授权"
        case .unknown:
            return "不可用"
        @unknown default:
            return "不可用"
        }
    }
}

// MARK: - 传感器单例缓存

/// 传感器读数缓存：内部持有一个 CMMotionManager 和一个 CMAltimeter，
/// 第一次被读时才启动；各传感器 0.5 秒间隔，后台队列回调；
/// 每次回调把最新值写进缓存（NSLock 保护）。
/// 记“最后读取时间”：超过 5 秒没人读就停掉全部更新（省电），下次再被读时重新启动。
/// 启动前先判断各传感器是否可用，不可用就不启动、对应项保持“不可用”。
/// CoreMotion 不需要用户授权弹窗，不用处理权限。
private final class dx4SensorMonitor {
    static let shared = dx4SensorMonitor()

    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let lock = NSLock()
    private let stopQueue = DispatchQueue(label: "com.suzuki.systeminfo.dx4SensorStop")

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

    /// 加速度文本，如“x=0.01 y=0.02 z=-0.98 m/s²”；无缓存返回“不可用”。
    func dx4AccelerationText() -> String {
        dx4NoteRead()
        lock.lock()
        defer { lock.unlock() }
        guard let acceleration = cachedAcceleration else { return "不可用" }
        return String(format: "x=%.2f y=%.2f z=%.2f m/s²",
                      acceleration.x, acceleration.y, acceleration.z)
    }

    /// 陀螺仪文本，如“x=0.00 y=0.00 z=0.01 rad/s”；无缓存返回“不可用”。
    func dx4RotationRateText() -> String {
        dx4NoteRead()
        lock.lock()
        defer { lock.unlock() }
        guard let rotationRate = cachedRotationRate else { return "不可用" }
        return String(format: "x=%.2f y=%.2f z=%.2f rad/s",
                      rotationRate.x, rotationRate.y, rotationRate.z)
    }

    /// 磁力计文本，如“x=12.3 y=-45.6 z=20.1 μT”；无缓存返回“不可用”。
    func dx4MagneticFieldText() -> String {
        dx4NoteRead()
        lock.lock()
        defer { lock.unlock() }
        guard let magneticField = cachedMagneticField else { return "不可用" }
        return String(format: "x=%.1f y=%.1f z=%.1f μT",
                      magneticField.x, magneticField.y, magneticField.z)
    }

    /// 气压文本：CMAltimeter 给的是 kPa，×10 换算成 hPa，如“1013.2 hPa”；无缓存返回“不可用”。
    func dx4PressureText() -> String {
        dx4NoteRead()
        lock.lock()
        defer { lock.unlock() }
        guard let pressureKPa = cachedPressureKPa else { return "不可用" }
        return String(format: "%.1f hPa", pressureKPa * 10)
    }

    /// 相对海拔文本：CMAltimeter 给的是相对海拔（米），如“+1.2 m”；无缓存返回“不可用”。
    func dx4RelativeAltitudeText() -> String {
        dx4NoteRead()
        lock.lock()
        defer { lock.unlock() }
        guard let relativeAltitude = cachedRelativeAltitude else { return "不可用" }
        return String(format: "%+.1f m", relativeAltitude)
    }

    // MARK: - 启动 / 停止

    /// 记一次读取时间；没在跑就启动；并重新安排 5 秒后的停表检查。
    private func dx4NoteRead() {
        var shouldStart = false
        lock.lock()
        lastReadTime = Date()
        if !isRunning {
            shouldStart = true
        }
        lock.unlock()
        if shouldStart {
            let started = dx4StartUpdates()
            lock.lock()
            isRunning = started
            lock.unlock()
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
    private func dx4StopIfIdle() {
        var shouldStop = false
        lock.lock()
        if isRunning && Date().timeIntervalSince(lastReadTime) >= 5.0 {
            isRunning = false
            shouldStop = true
        }
        lock.unlock()
        if shouldStop {
            dx4StopUpdates()
        }
    }
}
