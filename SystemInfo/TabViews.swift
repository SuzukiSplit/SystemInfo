import SwiftUI

// MARK: - 温度 / 充电器 / 历史三个标签
//
// 版式与电源标签同一套 MiniWatts 组件（MWPanel / MWMetric / MWBarRow /
// MWDetailRow / MWEmptyNote / MWThermalStatePanel / MWPowerChartView，
// 都在 BatteryDetailView.swift 里，internal 共用，不再各写一套）。
// 数据：温度、充电器两个标签各有一个自己的 ViewModel，每 2 秒读一次
// DeviceInfo.dx6HIDSnapshot()（带 2 秒缓存，与主列表、电源标签同一窗口，
// 不重复做 HID I/O）；历史标签没有自己的定时器，只读 App 级单例
// BatteryChargeSession（进行中）+ BatteryHistoryStore（已结束会话与曲线）。
// iOS 16.0+、Swift 5：不用 @Observable / .onChange(of:initial:) /
// .containerRelativeFrame / nonisolated；全部用 @StateObject + ObservableObject。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、
// 但能用 →“未获得数据”；“不可用”只留给真正没有这项能力/接口的情况。
// 拿不到的项显示 —（脚注写原因），绝不编假数据。
// 注意：这里不画 MiniWatts 的热力图——只有一个电池温度中位数加一串
// 传感器读数，没有位置数据，画示意图会误导；传感器只按名列表。

// MARK: - 温度标签

@MainActor
final class ThermalViewModel: ObservableObject {
    @Published var hid: HIDPowerSnapshot = .empty
    @Published var registryBatteryTemp: Double?
    @Published var thermalState: ProcessInfo.ThermalState = .nominal
    var isAppActive = true
    /// 主列表的“实时刷新”开关（ContentView 传进来的 Binding）：关了就停刷。
    var liveRefreshEnabled: Binding<Bool>

    private var refreshTask: Task<Void, Never>?

    init(liveRefreshEnabled: Binding<Bool>) {
        self.liveRefreshEnabled = liveRefreshEnabled
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.isAppActive && self.liveRefreshEnabled.wrappedValue {
                    await self.refresh()
                }
            }
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    /// HID 快照 + 注册表单点温度都在后台读（IOKit/HID 不占主线程）。
    func refresh() async {
        let (snapshot, registryTemp) = await Task.detached(priority: .utility) {
            (DeviceInfo.dx6HIDSnapshot(), DeviceInfo.dx6RegistryBatteryTempCelsius())
        }.value
        self.hid = snapshot
        self.registryBatteryTemp = registryTemp
        self.thermalState = ProcessInfo.processInfo.thermalState
    }

    /// 电池温度：HID 4 键中位数优先，读不全退回注册表单点，都没有就是 nil。
    var batteryTempCelsius: Double? { hid.batteryTempMedian ?? registryBatteryTemp }
    /// 电池温度的来源脚注：中位数时写清是哪 4 个键，单点时写清是注册表值。
    var batteryTempSource: String? {
        if hid.batteryTempMedian != nil {
            return "4 个传感器中位数（TG0B/TG0C/TG0H/TG0V）"
        }
        if registryBatteryTemp != nil {
            return "单点（注册表 Temperature，未读全 4 个传感器）"
        }
        return "未获得数据"
    }
    /// 温度传感器列表：最热的在最前面；tcal 校准常数排在最后面（值不动，不是温度）。
    var tempSensorsSorted: [HIDTempReading] {
        hid.tempSensors.sorted { left, right in
            if left.isCalibration != right.isCalibration { return !left.isCalibration }
            return left.value > right.value
        }
    }
    /// 背景光晕颜色：最热传感器温度着色，没有读数时按系统热状态。
    var glowColor: Color {
        if let hottest = hid.hottestTemp { return mwTempColor(hottest) }
        if thermalState == .serious || thermalState == .critical { return MWColor.danger }
        return MWColor.loss
    }
}

struct ThermalTabView: View {
    @StateObject private var viewModel: ThermalViewModel
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var shareViewModel: SystemInfoViewModel

    init(liveRefreshEnabled: Binding<Bool>, shareViewModel: SystemInfoViewModel) {
        _viewModel = StateObject(wrappedValue: ThermalViewModel(liveRefreshEnabled: liveRefreshEnabled))
        self.shareViewModel = shareViewModel
    }

    var body: some View {
        Group {
            ScrollView {
                VStack(spacing: 14) {
                    thermalStatePanel
                    batteryTempPanel
                    cpuTempPanel
                    sensorsPanel
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await viewModel.refresh()
            }
            .background(MWBackdrop(glowColor: viewModel.glowColor))
        }
        .navigationTitle("温度")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareButton(viewModel: shareViewModel)
            }
        }
        .task {
            await viewModel.refresh()
        }
        .onChange(of: scenePhase) { phase in
            viewModel.isAppActive = (phase == .active)
        }
    }

    // MARK: - ① 系统热状态（与电源标签的温度面板同一份组件）

    private var thermalStatePanel: some View {
        MWPanel(title: "系统热状态", icon: "cpu") {
            MWThermalStatePanel(
                title: mwThermalTitle(viewModel.thermalState),
                color: mwThermalColor(viewModel.thermalState),
                note: mwThermalNote(viewModel.thermalState),
                severity: mwThermalSeverity(viewModel.thermalState),
                activeLabel: mwThermalTitle(viewModel.thermalState),
                temperatureCelsius: viewModel.batteryTempCelsius,
                tempFootnote: viewModel.batteryTempSource)
        }
    }

    // MARK: - ② 电池温度：4 个键各自的值 + 中位数

    private var batteryTempPanel: some View {
        MWPanel(title: "电池温度", icon: "thermometer.medium",
                trailing: viewModel.hid.batteryTempKeyCount > 0 ? "\(viewModel.hid.batteryTempKeyCount)/4 个传感器" : nil) {
            VStack(spacing: 0) {
                let keys = ["TG0B", "TG0C", "TG0H", "TG0V"]
                ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                    let value = viewModel.hid.tempSensors.first { $0.key == key }?.value
                    MWDetailRow(label: key,
                                value: value.map { String(format: "%.1f °C", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据")
                    if index < keys.count - 1 { Divider() }
                }
                Divider()
                MWDetailRow(label: "中位数",
                            value: viewModel.hid.batteryTempMedian.map { String(format: "%.1f °C", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "未获得数据")
            }
            Text("4 个全读到时取中位数（TG0B 充电时偏高，取最大值会虚高）；读不全时电源标签显示注册表单点。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }

    // MARK: - ③ CPU 温度：无公开 API，显示“不可用”

    private var cpuTempPanel: some View {
        MWPanel(title: "CPU 温度", icon: "cpu") {
            MWMetric(caption: "CPU 温度", value: "—", unit: nil, color: .secondary, size: 20,
                     footnote: "不可用")
            MWEmptyNote(icon: "info.circle", text: "没有公开 API 可以读取 CPU 温度")
        }
    }

    // MARK: - ④ 传感器温度列表（HID 实测，按名排，不画位置示意图）

    private var sensorsPanel: some View {
        MWPanel(title: "传感器温度", icon: "thermometer.sun",
                trailing: viewModel.hid.tempSensors.isEmpty ? nil : "\(viewModel.hid.tempSensors.count) 个传感器") {
            if viewModel.hid.tempSensors.isEmpty {
                MWEmptyNote(icon: "thermometer.medium", text: "未获得数据")
            } else {
                VStack(spacing: 0) {
                    // id 用 offset：传感器名会重复（iPhone 17 上 4 个都叫
                    // "gas gauge battery"），用名做 id 会撞车。
                    ForEach(Array(viewModel.tempSensorsSorted.enumerated()), id: \.offset) { index, sensor in
                        MWDetailRow(
                            label: sensor.key.isEmpty ? sensor.name : "\(sensor.name)（\(sensor.key)）",
                            value: sensor.isCalibration
                                ? String(format: "%.1f °C（校准常数）", locale: Locale(identifier: "en_US_POSIX"), sensor.value)
                                : String(format: "%.1f °C", locale: Locale(identifier: "en_US_POSIX"), sensor.value))
                        if index < viewModel.tempSensorsSorted.count - 1 { Divider() }
                    }
                }
                Text("温度是实测的，位置不是：iOS 只给传感器名和温度，不给坐标，这里只按名列表，不画示意图。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.top, 8)
            }
        }
    }
}

// MARK: - 充电器标签

@MainActor
final class AdapterViewModel: ObservableObject {
    @Published var hid: HIDPowerSnapshot = .empty
    var isAppActive = true
    /// 主列表的“实时刷新”开关（ContentView 传进来的 Binding）：关了就停刷。
    var liveRefreshEnabled: Binding<Bool>

    private var refreshTask: Task<Void, Never>?

    init(liveRefreshEnabled: Binding<Bool>) {
        self.liveRefreshEnabled = liveRefreshEnabled
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.isAppActive && self.liveRefreshEnabled.wrappedValue {
                    await self.refresh()
                }
            }
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    func refresh() async {
        let snapshot = await Task.detached(priority: .utility) {
            DeviceInfo.dx6HIDSnapshot()
        }.value
        self.hid = snapshot
    }

    var adapter: HIDAdapterInfo? { hid.adapter }
    /// 插着充电器（有线轨或无线轨任一有电压）。
    var isConnected: Bool { hid.inputVolts != nil || hid.wirelessVolts != nil }
    var isWireless: Bool { hid.isWireless }
    var inputWatts: Double? { hid.inputWatts }
    var ratedWatts: Double? { adapter?.wattsRated }
    /// 输入功率占额定功率的比例（0...1）。
    var utilisation: Double? {
        guard let input = hid.inputWatts, let rated = ratedWatts, rated > 0 else { return nil }
        return min(input / rated, 1)
    }
    var negotiated: HIDAdapterProfile? { adapter?.negotiatedProfile }
    var transportText: String {
        if isWireless { return "无线" }
        return isConnected ? "USB-C" : "未连接"
    }

    /// 协商电压 − 端口实测电压 = 线缆 + 两个插头的压降（MiniWatts 的算法：
    /// 协商电压是合同值、端口电压是实测值，固定档位下两者之差就是压降）。
    var voltageDropVolts: Double? {
        guard !isWireless, let measured = hid.inputVolts, measured > 0.5,
              let contract = adapter?.voltageMillivolts, contract > 0 else { return nil }
        return Double(contract) / 1000 - measured
    }

    /// 输入电流占协商电流的比例（0...1）：判断电压塌陷时用。
    var inputCurrentUtilisation: Double? {
        guard !isWireless, hid.partialInputWatts == nil, !mayReadHalf,
              let current = hid.inputAmps,
              let ceiling = adapter?.currentMilliamps, ceiling > 0 else { return nil }
        return current / (Double(ceiling) / 1000)
    }

    /// 线缆电阻（单次采样）：压降 / 电流。电流 <0.15 A 时压降在传感器噪声里，
    /// 除出来是大数，没有意义，直接不算；输入不可信（partial）或可能读半
    /// （18 Pro Max >30W，见 dx6ReadsHalfAtHighPower）时也不算——
    /// 不是 UI 特殊处理，是不拿可疑数据算派生数。
    var pathResistanceMilliohms: Double? {
        guard hid.partialInputWatts == nil, !mayReadHalf,
              let drop = voltageDropVolts, drop > 0,
              let current = hid.inputAmps, current >= 0.15 else { return nil }
        return drop / current * 1000
    }

    /// 路径损耗功率 = 压降 × 电流（单次采样，仅供参考）。
    var pathLossWatts: Double? {
        guard let drop = voltageDropVolts, drop > 0,
              let current = hid.inputAmps, current >= 0.15 else { return nil }
        return drop * current
    }

    /// 18 Pro 世代 + 协商档位 >30W 时输入电流可能只读到一半：线缆电阻、
    /// 电流占比这些派生数不能用（见 DeviceInfo+HID.swift 的注释）。
    /// UI 上不挂警告、不修正数字，只在这里拦住派生计算。
    var mayReadHalf: Bool {
        DeviceInfo.dx6ReadsHalfAtHighPower && (negotiated?.watts ?? 0) > 30
    }

    /// 输入电压塌陷：压降超过合同电压 5%（PD 固定档位允许的调节容差），
    /// 同时输入电流不到协商值六成——两者一起出现才是充电 IC 在限流保电压。
    var isInputSagging: Bool {
        guard let drop = voltageDropVolts, drop > 0,
              let contract = adapter?.voltageMillivolts, contract > 0,
              let utilisation = inputCurrentUtilisation else { return false }
        return drop / (Double(contract) / 1000) >= 0.05 && utilisation < 0.6
    }

    var cableVerdict: String? {
        guard let resistance = pathResistanceMilliohms else { return nil }
        if resistance < 200 { return "线缆电阻低，路径损耗小" }
        if resistance < 400 { return "线缆电阻一般" }
        return "线缆电阻偏高，换根线可能充得更快"
    }

    var glowColor: Color {
        if !isConnected { return MWColor.loss }
        if isWireless { return MWColor.wireless }
        return MWColor.accent
    }
}

/// PD 档位行：当前协商中的那档青底 + 青字，其余灰底（MiniWatts 的 ProfileRow）。
struct MWProfileRow: View {
    let profile: HIDAdapterProfile
    let isCurrent: Bool

    var body: some View {
        HStack {
            Image(systemName: isCurrent ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 12))
                .foregroundColor(isCurrent ? MWColor.accent : .secondary)
            Text(String(format: "%.1f V × %.2f A", locale: Locale(identifier: "en_US_POSIX"),
                        Double(profile.voltageMillivolts) / 1000, Double(profile.currentMilliamps) / 1000))
                .font(.system(size: 13, design: .monospaced))
            Spacer()
            Text("\(dxFormatPowerValue(profile.watts)) W")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(isCurrent ? MWColor.accent : .primary)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(isCurrent ? MWColor.accent.opacity(0.12) : Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8))
    }
}

struct AdapterTabView: View {
    @StateObject private var viewModel: AdapterViewModel
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var shareViewModel: SystemInfoViewModel

    init(liveRefreshEnabled: Binding<Bool>, shareViewModel: SystemInfoViewModel) {
        _viewModel = StateObject(wrappedValue: AdapterViewModel(liveRefreshEnabled: liveRefreshEnabled))
        self.shareViewModel = shareViewModel
    }

    var body: some View {
        Group {
            ScrollView {
                VStack(spacing: 14) {
                    if !viewModel.isConnected {
                        notConnectedPanel
                    } else {
                        if viewModel.isInputSagging {
                            saggingBanner
                        }
                        drawPanel
                        handshakePanel
                        profilesPanel
                        railsPanel
                        if !viewModel.isWireless {
                            cablePanel
                        }
                    }
                    // 未插充电器时也显示实时轨（全是 —，与 MiniWatts 一致）。
                    if !viewModel.isConnected {
                        railsPanel
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await viewModel.refresh()
            }
            .background(MWBackdrop(glowColor: viewModel.glowColor))
        }
        .navigationTitle("充电器")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareButton(viewModel: shareViewModel)
            }
        }
        .task {
            await viewModel.refresh()
        }
        .onChange(of: scenePhase) { phase in
            viewModel.isAppActive = (phase == .active)
        }
    }

    // MARK: - 未连接 / 电压塌陷横幅

    private var notConnectedPanel: some View {
        MWPanel(title: "充电器", icon: "powerplug.fill") {
            MWEmptyNote(icon: "powerplug.fill", text: "未连接充电器")
        }
    }

    private var saggingBanner: some View {
        MWPanel(title: nil, icon: nil) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(MWColor.danger)
                Text("输入电压明显塌陷：充电 IC 可能在限流保电压，换根线或换个口可能充得更快。")
                    .font(.system(size: 13))
            }
        }
    }

    // MARK: - ① 功率对照（输入功率 / 额定功率 + 利用率）

    private var drawPanel: some View {
        MWPanel(title: "功率对照", icon: "gauge.with.dots.needle.67percent",
                trailing: viewModel.transportText) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(viewModel.inputWatts.map(dxFormatPowerValue) ?? "—")
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .foregroundColor(viewModel.inputWatts == nil ? .secondary : MWColor.accent)
                Text("W")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundColor(.secondary)
                Text(" / 额定 ")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                Text(viewModel.ratedWatts.map(dxFormatPowerValue) ?? "—")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary)
                Text("W")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            MWBarRow(title: "充电器利用率", subtitle: nil,
                     value: viewModel.utilisation.map { String(format: "%.0f%%", locale: Locale(identifier: "en_US_POSIX"), $0 * 100) } ?? "—",
                     valueColor: (viewModel.utilisation ?? 0) > 0.75 ? MWColor.battery : MWColor.loss,
                     fraction: viewModel.utilisation,
                     barColor: (viewModel.utilisation ?? 0) > 0.75 ? MWColor.battery : MWColor.loss)
            Text("没跑满的常见原因：系统热节流、充电暂停、电量超过 80% 后涓流、无线充电、线缆压降。")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }

    // MARK: - ② 握手（PD 协商信息，有值的行才显示）

    private var handshakePanel: some View {
        MWPanel(title: "握手信息", icon: "person.text.rectangle") {
            let adapter = viewModel.adapter
            let rows: [(String, String)] = [
                ("名称", adapter?.name),
                ("制造商", adapter?.manufacturer),
                ("型号", adapter?.model),
                ("序列号", adapter?.serial),
                ("来源", adapter?.source),
                ("功率档", adapter?.powerTier.map { "Tier \($0)" }),
                ("协商上限", viewModel.negotiated.map {
                    String(format: "%.1f V × %.2f A", locale: Locale(identifier: "en_US_POSIX"),
                           Double($0.voltageMillivolts) / 1000, Double($0.currentMilliamps) / 1000)
                }),
                ("传输方式", viewModel.transportText)
            ].compactMap { label, value in value.map { (label, $0) } }
            if rows.isEmpty {
                MWEmptyNote(icon: "person.text.rectangle", text: "未获得数据")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.0) { index, row in
                        MWDetailRow(label: row.0, value: row.1)
                        if index < rows.count - 1 { Divider() }
                    }
                }
                Text("协商电压/电流是协商上限，不是实时功率，别当实时值看。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.top, 8)
            }
        }
    }

    // MARK: - ③ PD 档位

    private var profilesPanel: some View {
        MWPanel(title: "PD 档位", icon: "list.bullet",
                trailing: viewModel.adapter?.profiles.isEmpty == false ? "\(viewModel.adapter?.profiles.count ?? 0) 档" : nil) {
            if let profiles = viewModel.adapter?.profiles, !profiles.isEmpty {
                VStack(spacing: 6) {
                    // id 用 offset：档位 Index 理论上唯一，但不拿它赌，
                    // 万一菜单里有重复 Index 也不撞车。
                    ForEach(Array(profiles.enumerated()), id: \.offset) { _, profile in
                        MWProfileRow(profile: profile,
                                     isCurrent: viewModel.negotiated?.voltageMillivolts == profile.voltageMillivolts
                                        && viewModel.negotiated?.currentMilliamps == profile.currentMilliamps)
                    }
                }
            } else {
                MWEmptyNote(icon: "list.bullet", text: "未获得数据")
            }
        }
    }

    // MARK: - ④ 实时轨（USB-C / 无线 / 电池轨）

    private var railsPanel: some View {
        MWPanel(title: "实时轨", icon: "bolt.horizontal") {
            VStack(spacing: 0) {
                railRow(title: "USB-C 输入",
                        volts: viewModel.hid.inputVolts, amps: viewModel.hid.inputAmps,
                        color: MWColor.accent)
                Divider()
                railRow(title: "无线输入",
                        volts: viewModel.hid.wirelessVolts, amps: viewModel.hid.wirelessAmps,
                        color: MWColor.wireless)
                Divider()
                railRow(title: "电池轨",
                        volts: viewModel.hid.batteryRailVolts, amps: viewModel.hid.batteryRailAmps,
                        color: MWColor.battery)
            }
        }
    }

    private func railRow(title: String, volts: Double?, amps: Double?, color: Color) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            Spacer()
            Text(railVoltsAmpsText(volts: volts, amps: amps))
                .font(.system(size: 12, design: .monospaced))
            Text(railWattsText(volts: volts, amps: amps))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(volts == nil || amps == nil ? .secondary : color)
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.vertical, 6)
    }

    private func railVoltsAmpsText(volts: Double?, amps: Double?) -> String {
        guard let volts, let amps else { return "—" }
        return String(format: "%.2f V × %.2f A", locale: Locale(identifier: "en_US_POSIX"), volts, amps)
    }

    private func railWattsText(volts: Double?, amps: Double?) -> String {
        guard let volts, let amps else { return "—" }
        return "\(dxFormatPowerValue(volts * amps)) W"
    }

    // MARK: - ⑤ 线缆与连接（单次采样，仅供参考）

    private var cablePanel: some View {
        MWPanel(title: "线缆与连接", icon: "cable.connector.horizontal") {
            if let resistance = viewModel.pathResistanceMilliohms {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        MWMetric(caption: "线缆电阻",
                                 value: String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), resistance),
                                 unit: "mΩ",
                                 color: resistance < 200 ? MWColor.battery : (resistance < 400 ? .primary : MWColor.loss),
                                 size: 20, footnote: nil)
                        MWMetric(caption: "电压降",
                                 value: viewModel.voltageDropVolts.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "—",
                                 unit: "V", color: .primary, size: 20, footnote: nil)
                    }
                    HStack(spacing: 10) {
                        MWMetric(caption: "路径损耗",
                                 value: viewModel.pathLossWatts.map(dxFormatPowerValue) ?? "—",
                                 unit: viewModel.pathLossWatts == nil ? nil : "W",
                                 color: viewModel.pathLossWatts == nil ? .secondary : MWColor.loss,
                                 size: 20, footnote: nil)
                        MWMetric(caption: "电流占比",
                                 value: viewModel.inputCurrentUtilisation.map { String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), $0 * 100) } ?? "—",
                                 unit: viewModel.inputCurrentUtilisation == nil ? nil : "%",
                                 color: .primary, size: 20, footnote: nil)
                    }
                    Text(viewModel.cableVerdict ?? "")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("单次采样算的，仅供参考。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                MWEmptyNote(icon: "cable.connector.horizontal", text: "电流太小或输入不可信，算不出线缆电阻")
            }
        }
    }
}

// MARK: - 历史标签

struct HistoryTabView: View {
    @ObservedObject var session = BatteryChargeSession.shared
    @ObservedObject var history = BatteryHistoryStore.shared
    @ObservedObject var shareViewModel: SystemInfoViewModel

    init(shareViewModel: SystemInfoViewModel) {
        self.shareViewModel = shareViewModel
    }

    var body: some View {
        Group {
            ScrollView {
                VStack(spacing: 14) {
                    if session.hasSession {
                        inProgressPanel
                    }
                    totalsPanel
                    sessionsList
                    curvePanel
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(MWBackdrop(glowColor: session.hasSession ? MWColor.accent : MWColor.loss))
        }
        .navigationTitle("历史")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareButton(viewModel: shareViewModel)
            }
        }
    }

    // MARK: - ① 进行中（本次充电，蓝边框高亮在 Panel 外框上体现为标题栏）

    private var inProgressPanel: some View {
        MWPanel(title: "进行中", icon: "bolt.fill",
                trailing: sessionDurationText) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    MWMetric(caption: "充入电量",
                             value: session.hasPowerSample ? dxFormatPowerValue(session.sessionWh) : "—",
                             unit: session.hasPowerSample ? "Wh" : nil,
                             color: session.hasPowerSample ? MWColor.battery : .secondary,
                             size: 20,
                             footnote: session.hasPowerSample ? nil : "未获得数据")
                    MWMetric(caption: "充入",
                             value: session.hasPowerSample ? String(format: "%.0f", session.sessionMah) : "—",
                             unit: session.hasPowerSample ? "mAh" : nil,
                             color: session.hasPowerSample ? MWColor.battery : .secondary,
                             size: 20,
                             footnote: session.hasPowerSample ? nil : "未获得数据")
                }
                HStack(spacing: 10) {
                    MWMetric(caption: "峰值功率",
                             value: session.hasPowerSample ? dxFormatPowerValue(session.sessionPeakWatts) : "—",
                             unit: session.hasPowerSample ? "W" : nil,
                             color: session.hasPowerSample ? .primary : .secondary,
                             size: 20,
                             footnote: session.hasPowerSample ? nil : "未获得数据")
                    MWMetric(caption: "充电器",
                             value: session.sessionChargerName ?? "未知",
                             unit: nil, color: .primary, size: 20, footnote: nil)
                }
            }
        }
    }

    private var sessionDurationText: String {
        guard session.hasSession, let start = session.sessionStart else { return "" }
        let end = session.sessionEnd ?? Date()
        let seconds = end.timeIntervalSince(start)
        if seconds < 60 { return "不到 1 分钟" }
        return dxFormatMinutes(seconds / 60)
    }

    // MARK: - ② 全部会话（本次 App 运行内，没有持久化）

    private var totalsPanel: some View {
        let pastWh = history.pastSessions.reduce(0) { $0 + $1.deliveredWh }
        let pastMah = history.pastSessions.reduce(0) { $0 + $1.storedMah }
        let totalWh = pastWh + (session.hasSession ? session.sessionWh : 0)
        let totalMah = pastMah + (session.hasSession ? session.sessionMah : 0)
        let count = history.pastSessions.count + (session.hasSession ? 1 : 0)
        return MWPanel(title: "全部会话", icon: "sum",
                       trailing: count > 0 ? "\(count) 次" : nil) {
            if count == 0 {
                MWEmptyNote(icon: "powerplug.fill", text: "插上充电器开始记录")
            } else {
                HStack(spacing: 10) {
                    MWMetric(caption: "充入总电量",
                             value: dxFormatPowerValue(totalWh), unit: "Wh",
                             color: MWColor.battery, size: 20, footnote: nil)
                    MWMetric(caption: "充入总量",
                             value: String(format: "%.0f", totalMah), unit: "mAh",
                             color: MWColor.battery, size: 20, footnote: nil)
                    MWMetric(caption: "会话数",
                             value: "\(count)", unit: "次",
                             color: .primary, size: 20, footnote: nil)
                }
                Text("只记本次 App 运行内的会话，没有持久化，关 App 清零。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - ③ 会话行（最新的在最前面）

    private var sessionsList: some View {
        Group {
            if history.pastSessions.isEmpty {
                EmptyView()
            } else {
                VStack(spacing: 14) {
                    ForEach(history.pastSessions) { past in
                        MWPanel(title: nil, icon: nil) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(past.chargerName ?? "未知充电器")
                                        .font(.system(size: 14, weight: .semibold))
                                    Spacer()
                                    Text(past.hasPowerSample ? "\(dxFormatPowerValue(past.deliveredWh)) Wh" : "—")
                                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                                        .foregroundColor(past.hasPowerSample ? MWColor.battery : .secondary)
                                }
                                HStack(spacing: 8) {
                                    Text("\(dxSessionDate(past.start)) · \(dxFormatMinutes(past.durationSeconds / 60))")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(pastLevelRange(past))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                Text("峰值 \(past.hasPowerSample ? "\(dxFormatPowerValue(past.peakWatts)) W" : "—") · 充入 \(past.hasPowerSample ? String(format: "%.0f mAh", past.storedMah) : "—")")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func pastLevelRange(_ past: PastChargeSession) -> String {
        guard let start = past.levelStart, let end = past.levelEnd else { return "" }
        return "\(Int((start * 100).rounded()))% → \(Int((end * 100).rounded()))%"
    }

    // MARK: - ④ 功率曲线历史（近 3 分钟，电源标签同款采样）

    private var curvePanel: some View {
        MWPanel(title: "功率曲线", icon: "waveform.path.ecg",
                trailing: "\(history.powerSamples.count) 个采样") {
            MWPowerChartView(samples: history.powerSamples,
                             color: historyCurveColor,
                             directionText: "近 3 分钟",
                             yDomain: historyChartYDomain)
        }
    }

    private var historyCurveColor: Color {
        guard let last = history.powerSamples.last else { return .secondary }
        return last.watts >= 0 ? MWColor.battery : MWColor.loss
    }

    private var historyChartYDomain: ClosedRange<Double> {
        let watts = history.powerSamples.map(\.watts)
        guard let maxV = watts.max(), let minV = watts.min() else { return 0...5 }
        let lo = min(0, minV * 1.25)
        let hi: Double
        if maxV <= 0 {
            hi = max(1, abs(minV) * 1.25)
        } else {
            hi = max(5, maxV * 1.25)
        }
        return lo...hi
    }
}

/// 会话开始时间："2026-11-29 21:30"。
private func dxSessionDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.string(from: date)
}

// MARK: - 预览

struct TabViews_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
