import SwiftUI
import Charts

// MARK: - 电池详情页（MiniWatts 风格重做，1–9 段）
//
// 版式参考开源项目 MiniWatts（Apache 2.0，见 MINIWATTS_UI_RESEARCH.md）：
// ScrollView + 一列 Panel 卡片 + Backdrop 背景（渐变 + 网格 + 顶部光晕）；
// PowerRing 圆环、Metric、Pill、BarRow、DetailRow、PowerFlowBar、
// Swift Charts 近 3 分钟曲线。只学视觉层和组件写法，按中文文案和
// iOS 16 兼容性重写，没有整文件复制。
// 数据：全部复用 DeviceInfo.collectBatteryDynamic() 的电池项（2 秒刷新，
// 只读电池组，不跑全量 collectDynamic()，不碰 CPU/网速基线）；
// 不接新数据源、不直接调 IOKit、不改数据层。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、
// 但能用 →“未获得数据”；“不可用”只留给真正没有这项能力/接口的情况。
// 拿不到的项显示 —（脚注写原因），绝不编假数据。
// 液态玻璃只加在 Hero 面板外层，全部用 GlassStyle.swift 的 helper
//（内部已包 #available(iOS 26, *)）。
// iOS 16.0+、Swift 5：不用 @Observable / .onChange(of:initial:) /
// .containerRelativeFrame / nonisolated；Charts 是 iOS 16+，能用。
// 已知：详情页打开时主列表定时器还在跑（它只刷主列表自己的全量，
// 详情页不再碰 CPU/网速基线，两边互不干扰，不用去停它）；
// 电压/电流由数据层 extraBatteryDynamicValues() 提供（同一趟
// dx1SmartBatteryProperties() 里取 Voltage / InstantAmperage），主列表不显示
// 这两项（ContentView 的 refreshDynamic 只更新已有的 label，不新增行）。
// 本次充电会话存在 App 级单例 BatteryChargeSession 里，页面关闭不清零，
// App 退出才清零（V2-F14）。

struct BatteryDetailView: View {
    @StateObject private var viewModel: BatteryDetailViewModel
    @Environment(\.scenePhase) private var scenePhase

    /// liveRefreshEnabled 由主列表传进来（ContentView 的 NavigationLink），
    /// 详情页定时器受它门控：主列表关掉实时刷新，详情页也停刷（V2-H11）。
    init(liveRefreshEnabled: Binding<Bool>) {
        _viewModel = StateObject(wrappedValue: BatteryDetailViewModel(liveRefreshEnabled: liveRefreshEnabled))
    }

    var body: some View {
        Group {
            if viewModel.values.isEmpty {
                // 首次还没拿到数据时显示加载占位，不是一片空白（同主列表 H7）。
                VStack {
                    Spacer()
                    ProgressView("正在加载电池信息…")
                    Spacer()
                }
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        heroPanel
                        batteryPanel
                        powerPathPanel
                        if viewModel.showForecast {
                            forecastPanel
                        }
                        capacityPanel
                        thermalPanel
                        sessionPanel
                        chartPanel
                        detailsPanel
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
        }
        .navigationTitle("电池详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.refresh()
        }
        // H2：App 进后台时暂停 2 秒定时器（同主列表）。
        .onChange(of: scenePhase) { phase in
            viewModel.isAppActive = (phase == .active)
        }
    }

    // MARK: - ① Hero 面板（无标题，PowerRing 单弧 = 电量）

    private var heroPanel: some View {
        GlassEffectContainerIfAvailable {
            MWPanel(useGlass: true) {
                VStack(spacing: 14) {
                    ZStack {
                        // 57 根刻度（280°，从 130° 起；大刻度每 7 根）。
                        MWPowerRingTicks()
                        // 底轨（280° 开口圆弧）。
                        Circle()
                            .trim(from: 0, to: 280.0 / 360.0)
                            .stroke(Color.secondary.opacity(0.14), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                            .rotationEffect(.degrees(130))
                            .frame(width: 192, height: 192)
                        // 电量弧：充电绿、平时蓝。
                        if let fraction = viewModel.levelFraction {
                            Circle()
                                .trim(from: 0, to: fraction * 280.0 / 360.0)
                                .stroke(viewModel.isCharging ? MWColor.battery : Color.blue, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                                .rotationEffect(.degrees(130))
                                .frame(width: 192, height: 192)
                        }
                        // 圆心：52pt 大字电量 + 充电状态 + 功率行。
                        VStack(spacing: 2) {
                            if let fraction = viewModel.levelFraction {
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text("\(Int((fraction * 100).rounded()))")
                                        .font(.system(size: 52, weight: .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .contentTransition(.identity)
                                    Text("%")
                                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                                        .foregroundColor(.secondary)
                                }
                            } else {
                                Text("未获得数据")
                                    .font(.headline)
                                    .foregroundColor(.secondary)
                            }
                            Text(viewModel.stateText)
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Text(viewModel.powerLineText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(viewModel.powerWatts != nil ? MWColor.battery : .secondary)
                        }
                    }
                    .frame(width: 232, height: 232)
                    // 状态 Pill 行（FlowRow 自动换行，V2-H18；小屏/大字体下不溢出）。
                    MWFlowRow(spacing: 6, lineSpacing: 6) {
                        MWPill(icon: viewModel.isCharging ? "bolt.fill" : "battery.50",
                               text: viewModel.stateText,
                               tint: viewModel.isCharging ? MWColor.accent : .secondary)
                        if viewModel.isLowPowerMode {
                            MWPill(icon: "battery.25", text: "低电量模式", tint: MWColor.loss)
                        }
                        if let temp = viewModel.temperatureCelsius {
                            MWPill(icon: "thermometer.medium",
                                   text: String(format: "%.1f °C", temp),
                                   tint: mwTempColor(temp))
                        }
                    }
                }
            }
        }
    }

    // MARK: - ② Battery 面板（电量条 + 电压 / 电流 / 温度三列）

    private var batteryPanel: some View {
        MWPanel(title: "电池", icon: "battery.100") {
            MWBarRow(title: "电量",
                     subtitle: viewModel.levelSubtitle,
                     value: viewModel.levelText,
                     valueColor: (viewModel.levelFraction ?? 1) <= 0.2 ? MWColor.danger : .primary,
                     fraction: viewModel.levelFraction,
                     barColor: (viewModel.levelFraction ?? 1) <= 0.2 ? MWColor.danger : MWColor.accent)
            HStack(spacing: 10) {
                MWMetric(caption: "电池电压",
                         value: viewModel.voltageVolts.map { String(format: "%.2f", $0) } ?? "—",
                         unit: "V",
                         color: .primary,
                         size: 20,
                         footnote: viewModel.voltageVolts == nil ? "未获得数据" : nil)
                MWMetric(caption: "电池电流",
                         value: viewModel.currentAmps.map { String(format: "%.2f", $0) } ?? "—",
                         unit: "A",
                         color: viewModel.currentAmps.map { $0 >= 0 ? MWColor.battery : MWColor.loss } ?? .secondary,
                         size: 20,
                         footnote: viewModel.currentAmps == nil ? "未获得数据" : nil)
                MWMetric(caption: "电池温度",
                         value: viewModel.temperatureCelsius.map { String(format: "%.1f", $0) } ?? "—",
                         unit: "°C",
                         color: viewModel.temperatureCelsius.map(mwTempColor) ?? .secondary,
                         size: 20,
                         footnote: viewModel.temperatureCelsius == nil ? "未获得数据" : nil)
            }
        }
    }

    // MARK: - ③ Power path 面板（三节点流向 + 2×2 Metric + 分流条）

    private var powerPathPanel: some View {
        MWPanel(title: "功率流", icon: "arrow.triangle.branch") {
            // 三节点流向（BattGUI 式，保留；样式改成 MiniWatts 配色）。
            // 系统节点充电时也亮：充电时系统也在耗电，只是输入功率未知、
            // 拆不出分流（V2-H22）；功率拿不到时三个节点都不亮。
            HStack(spacing: 0) {
                flowNode(icon: "powerplug.fill", title: "充电器",
                         subtitle: viewModel.chargerSubtitle,
                         active: viewModel.isCharging)
                flowArrow(active: viewModel.isCharging && viewModel.powerWatts != nil)
                flowNode(icon: "battery.100", title: "电池", subtitle: nil, active: true)
                flowArrow(active: viewModel.chargeDirection == .discharging && viewModel.powerWatts != nil)
                flowNode(icon: "cpu", title: "系统", subtitle: nil,
                         active: viewModel.powerWatts != nil)
            }
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    MWMetric(caption: "充电器输入", value: "—", unit: nil, color: .secondary, size: 22,
                             footnote: "未获得数据")
                    MWMetric(caption: "入电池",
                             value: viewModel.chargeInValue,
                             unit: viewModel.chargeInValue == "—" ? nil : "W",
                             color: viewModel.chargeInValue == "—" ? .secondary : MWColor.battery,
                             size: 22,
                             footnote: viewModel.chargeInFootnote)
                }
                HStack(spacing: 10) {
                    MWMetric(caption: "放电功率",
                             value: viewModel.dischargeValue,
                             unit: viewModel.dischargeValue == "—" ? nil : "W",
                             color: viewModel.dischargeValue == "—" ? .secondary : MWColor.loss,
                             size: 22,
                             footnote: viewModel.dischargeFootnote)
                    MWMetric(caption: "效率", value: "—", unit: nil, color: .secondary, size: 22,
                             footnote: "需输入功率")
                }
            }
            // 分流条：充电时只画入电池一段（输入未知，无法拆分损耗）；
            // 放电时整条琥珀（全部功率供系统使用）。
            MWPowerFlowBar(mode: viewModel.flowBarMode)
        }
    }

    /// 流向图里的一个节点：圆角矩形 + 图标 + 标题（+ 可选副标题）。
    /// 激活时图标和标题是主题色，闲置时是灰色。
    private func flowNode(icon: String, title: String, subtitle: String?, active: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(active ? .accentColor : .secondary)
                .frame(width: 56, height: 40)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            Text(title)
                .font(.caption)
                .foregroundColor(active ? .primary : .secondary)
            if let subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundColor(active ? .green : .secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 流向图里的箭头：有能量流过时是主题色，否则是灰色。
    private func flowArrow(active: Bool) -> some View {
        Image(systemName: "arrow.right")
            .font(.caption)
            .foregroundColor(active ? .accentColor : .secondary.opacity(0.5))
            .frame(width: 20)
    }

    // MARK: - ④ Charge forecast 面板（新增，仅充电中、电量 <100% 时显示）

    private var forecastPanel: some View {
        MWPanel(title: "充满预测", icon: "clock") {
            if let minutes100 = viewModel.minutesTo100 {
                HStack(spacing: 10) {
                    if let minutes80 = viewModel.minutesTo80 {
                        MWMetric(caption: "到 80%", value: dxFormatMinutes(minutes80), unit: nil,
                                 color: MWColor.battery, size: 22,
                                 footnote: "约 \(dxClockTime(afterMinutes: minutes80))")
                    }
                    MWMetric(caption: "到 100%", value: dxFormatMinutes(minutes100), unit: nil,
                             color: MWColor.battery, size: 22,
                             footnote: "约 \(dxClockTime(afterMinutes: minutes100))")
                }
                Text("按当前上升速度估算，80% 后充电变慢，时间约略，仅供参考。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            } else {
                MWEmptyNote(icon: "clock", text: viewModel.forecastEmptyReason)
            }
        }
    }

    // MARK: - ⑤ Capacity 面板（BarRow 形式）

    private var capacityPanel: some View {
        MWPanel(title: "容量对照", icon: "archivebox") {
            MWBarRow(title: "当前容量", subtitle: nil,
                     value: viewModel.maxCapacityText, valueColor: .primary,
                     fraction: viewModel.capacityFraction, barColor: MWColor.accent)
            MWBarRow(title: "设计容量", subtitle: nil,
                     value: viewModel.designCapacityText, valueColor: .primary,
                     fraction: viewModel.designCapacityMah != nil ? 1.0 : nil, barColor: .secondary)
            MWBarRow(title: "电池健康度", subtitle: nil,
                     value: viewModel.healthText, valueColor: viewModel.healthColor,
                     fraction: viewModel.healthFraction, barColor: viewModel.healthColor)
        }
    }

    // MARK: - ⑥ Temperature 面板（新增，系统热状态 + 电池温度，不画热力图）

    private var thermalPanel: some View {
        MWPanel(title: "温度状态", icon: "thermometer.medium") {
            HStack(spacing: 12) {
                Image(systemName: "cpu")
                    .font(.system(size: 26))
                    .foregroundColor(viewModel.thermalColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.thermalTitle)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundColor(viewModel.thermalColor)
                    Text(viewModel.thermalNote)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            // 6pt 严重度条（绿→黄→橙→红渐变）+ 四个 9pt 标签。
            VStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15)).frame(height: 6)
                        Capsule()
                            .fill(LinearGradient(colors: [MWColor.battery, MWColor.tempYellow, MWColor.tempOrange, MWColor.danger], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * viewModel.thermalSeverity, height: 6)
                    }
                }
                .frame(height: 6)
                HStack {
                    ForEach(["正常", "偏热", "过热", "严重过热"], id: \.self) { label in
                        Text(label)
                            .font(.system(size: 9))
                            .foregroundColor(label == viewModel.thermalTitle ? viewModel.thermalColor : .secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            // 只有一个电池温度传感器，只保留这一列，不凑三列摆两个 —。
            MWMetric(caption: "电池温度",
                     value: viewModel.temperatureCelsius.map { String(format: "%.1f", $0) } ?? "—",
                     unit: "°C",
                     color: viewModel.temperatureCelsius.map(mwTempColor) ?? .secondary,
                     size: 20,
                     footnote: viewModel.temperatureCelsius == nil ? "未获得数据" : nil)
        }
    }

    // MARK: - ⑦ This charge 面板（新增，本次充电积分，不做持久化）

    private var sessionPanel: some View {
        MWPanel(title: "本次充电", icon: "sum",
                trailing: viewModel.hasSession ? viewModel.sessionDurationText : nil) {
            if viewModel.hasSession {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        MWMetric(caption: "充入电量",
                                 value: viewModel.hasPowerSample ? dxFormatPowerValue(viewModel.sessionWh) : "—",
                                 unit: viewModel.hasPowerSample ? "Wh" : nil,
                                 color: viewModel.hasPowerSample ? MWColor.battery : .secondary,
                                 size: 20,
                                 footnote: viewModel.hasPowerSample ? nil : "未获得数据")
                        MWMetric(caption: "充入",
                                 value: viewModel.hasPowerSample ? String(format: "%.0f", viewModel.sessionMah) : "—",
                                 unit: viewModel.hasPowerSample ? "mAh" : nil,
                                 color: viewModel.hasPowerSample ? MWColor.battery : .secondary,
                                 size: 20,
                                 footnote: viewModel.hasPowerSample ? nil : "未获得数据")
                    }
                    HStack(spacing: 10) {
                        MWMetric(caption: "峰值功率",
                                 value: viewModel.hasPowerSample ? dxFormatPowerValue(viewModel.sessionPeakWatts) : "—",
                                 unit: viewModel.hasPowerSample ? "W" : nil,
                                 color: viewModel.hasPowerSample ? .primary : .secondary,
                                 size: 20,
                                 footnote: viewModel.hasPowerSample ? nil : "未获得数据")
                        MWMetric(caption: "本次充电时长", value: viewModel.sessionDurationText, unit: nil,
                                 color: .primary, size: 20, footnote: nil)
                    }
                }
            } else {
                MWEmptyNote(icon: "powerplug.fill", text: "插上充电器开始记录")
            }
        }
    }

    // MARK: - ⑧ Live chart 面板（新增，近 3 分钟功率曲线，Swift Charts）

    private var chartPanel: some View {
        MWPanel(title: "近 3 分钟", icon: "waveform.path.ecg",
                trailing: "\(viewModel.powerSamples.count) 个采样") {
            if viewModel.powerSamples.count >= 2 {
                Chart(viewModel.powerSamples) { sample in
                    AreaMark(x: .value("时间", sample.date), y: .value("功率", sample.watts))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [viewModel.chartColor.opacity(0.45), viewModel.chartColor.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("时间", sample.date), y: .value("功率", sample.watts))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(viewModel.chartColor)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: viewModel.chartYDomain)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3))
                }
                .frame(height: 130)
                HStack(spacing: 6) {
                    Capsule().fill(viewModel.chartColor).frame(width: 16, height: 2)
                    Text("功率").font(.system(size: 9)).foregroundColor(.secondary)
                    Spacer()
                    Text(viewModel.chartDirectionText).font(.system(size: 9)).foregroundColor(.secondary)
                }
            } else {
                MWEmptyNote(icon: "waveform.path.ecg", text: "再等几秒开始画曲线")
            }
        }
    }

    // MARK: - ⑨ Details 面板（DetailRow 样式，6 行顺序不变）

    private var detailsPanel: some View {
        MWPanel(title: "电池详情", icon: "list.bullet") {
            VStack(spacing: 0) {
                ForEach(Array(viewModel.detailItems.enumerated()), id: \.element.id) { index, item in
                    MWDetailRow(label: item.label, value: item.value)
                    if index < viewModel.detailItems.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }
}

// MARK: - 本次充电会话（App 级共享单例，V2-F14）

/// 本次充电累计存在这里，不做持久化：页面关闭不清零，App 退出自动清零；
/// 插上充电时 ViewModel 调 reset() 清零。ViewModel 只读它，不持有会话状态。
@MainActor
final class BatteryChargeSession: ObservableObject {
    static let shared = BatteryChargeSession()

    @Published var sessionWh: Double = 0
    @Published var sessionMah: Double = 0
    @Published var sessionPeakWatts: Double = 0
    @Published var sessionStart: Date?
    @Published var sessionEnd: Date?
    @Published var hasSession = false
    /// 功率是否至少拿到过一次采样（一直拿不到时充入/峰值格显示“—”，V2-H21）。
    @Published var hasPowerSample = false

    private var lastNoteDate: Date?

    private init() {}

    /// 每 2 秒调一次做积分（只在充电且功率拿得到时由 ViewModel 调）：
    /// Wh += 功率 × 间隔；mAh += |电流| × 间隔（V2-F13）；峰值取最大。
    /// 间隔 >10 秒视为断档（App 进后台定时器暂停，回来那一下不累计，
    /// 避免后台时间被算进去）。
    func note(powerWatts: Double, currentAmps: Double?, now: Date) {
        defer { lastNoteDate = now }
        guard let last = lastNoteDate else { return }
        let dt = now.timeIntervalSince(last)
        guard dt > 0 && dt <= 10 else { return }
        sessionWh += powerWatts * dt / 3600.0
        if let amps = currentAmps {
            sessionMah += abs(amps) * dt / 3600.0 * 1000.0
        }
        sessionPeakWatts = max(sessionPeakWatts, powerWatts)
        hasPowerSample = true
    }

    /// 插上充电时清零（下次插上重新开始记）。
    func reset() {
        sessionWh = 0
        sessionMah = 0
        sessionPeakWatts = 0
        sessionStart = nil
        sessionEnd = nil
        hasSession = false
        hasPowerSample = false
        lastNoteDate = nil
    }
}

// MARK: - ViewModel（后台线程读电池动态值，主线程刷新界面）

@MainActor
final class BatteryDetailViewModel: ObservableObject {
    /// 电池组动态值（label → value），只取 collectBatteryDynamic() 的电池项。
    @Published var values: [String: String] = [:]
    /// App 是否在前台活跃（进后台时为 false，定时器暂停，H2）。
    var isAppActive = true
    /// 主列表的“实时刷新”开关（ContentView 传进来的 Binding，V2-H11）：
    /// 关了就停刷，不再绕过开关。
    var liveRefreshEnabled: Binding<Bool>
    /// 本次充电会话（App 级单例，V2-F14）：ViewModel 只读它，不持有会话状态。
    let session = BatteryChargeSession.shared
    /// 电量采样（预测用）：(时间, 电量 0...1)，保留最近 10 分钟、最多 300 个（V2-F11）。
    @Published var levelSamples: [(date: Date, level: Double)] = []
    /// 功率采样（曲线用）：最近 90 次（2 秒 × 90 = 3 分钟），充电为正、放电为负。
    @Published fileprivate var powerSamples: [PowerSample] = []
    /// 系统热状态 + 低电量模式（公开 API，随 2 秒刷新一起读）。
    @Published var thermalState: ProcessInfo.ThermalState = .nominal
    @Published var isLowPowerMode = false

    private var refreshTask: Task<Void, Never>?
    private var wasCharging = false

    init(liveRefreshEnabled: Binding<Bool>) {
        self.liveRefreshEnabled = liveRefreshEnabled
        // 2 秒定时器：只刷电池动态值（同主列表的节奏），受实时刷新开关门控。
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

    /// 读一次电池动态值：collectBatteryDynamic() 后台算（只读电池组，
    /// 不跑全量 collectDynamic()，不碰 CPU/网速基线，V2-H11）。
    /// 充/放电功率的 label 会随插拔切换，新标签来了就清掉旧标签，避免两行并存
    ///（同主列表 refreshDynamic 里的处理）。读完后记采样、算积分、读热状态。
    func refresh() async {
        let all = await Task.detached(priority: .utility) {
            DeviceInfo.collectBatteryDynamic()
        }.value
        for v in all where v.section == "电池" {
            if v.label == "充电功率" { values.removeValue(forKey: "放电功率") }
            if v.label == "放电功率" { values.removeValue(forKey: "充电功率") }
            values[v.label] = v.value
        }
        recordSamples(now: Date())
    }

    /// 每 2 秒记一次采样：电量（预测用）、功率（曲线 + 本次充电积分）、
    /// 充电会话切换、热状态 + 低电量模式。
    private func recordSamples(now: Date) {
        // 电量采样：保留最近 10 分钟、最多 300 个（2 秒一采，300 个 = 10 分钟，V2-F11）。
        if let level = levelFraction {
            levelSamples.append((date: now, level: level))
            let cutoff = now.addingTimeInterval(-600)
            levelSamples.removeAll { $0.date < cutoff }
            if levelSamples.count > 300 { levelSamples.removeFirst(levelSamples.count - 300) }
        }
        // 功率采样：最近 90 次，充电为正、放电为负；方向未知时不记
        //（充电状态读不到不等于放电，别把未知记成负值，V2-H20）。
        if let watts = powerWatts, chargeDirection != .unknown {
            let signed = chargeDirection == .charging ? watts : -watts
            powerSamples.append(PowerSample(date: now, watts: signed))
            if powerSamples.count > 90 { powerSamples.removeFirst(powerSamples.count - 90) }
        }
        // 充电会话切换：开始充电清零累计，拔掉记结束时间（累计保留到下次插上，
        // 会话状态在单例里，页面关闭不清零，V2-F14）。
        if isCharging && !wasCharging {
            session.reset()
            session.sessionStart = now
            session.sessionEnd = nil
            session.hasSession = true
        } else if !isCharging && wasCharging {
            session.sessionEnd = now
        }
        wasCharging = isCharging
        // 本次充电积分：单例里按实际两次 note 间隔算（V2-F13 同步累计充入 mAh）。
        if isCharging, let watts = powerWatts {
            session.note(powerWatts: watts, currentAmps: currentAmps, now: now)
        }
        // 系统热状态 + 低电量模式（公开 API，不用新权限）。
        thermalState = ProcessInfo.processInfo.thermalState
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        // 会话单例变了（@Published 在单例上），本页也要刷新。
        objectWillChange.send()
    }

    // MARK: - 派生值（从已格式化的字符串里解析；解析失败 = 拿不到 → nil）

    /// 电量 0...1（"95%" → 0.95；"未获得数据" → nil）。
    var levelFraction: Double? { dxBatteryParsePercent(values["电量"]) }
    var levelText: String { values["电量"] ?? "未获得数据" }
    var stateText: String { values["充电状态"] ?? "未获得数据" }
    /// 充电方向三态（V2-H20）：充电状态读不到（“未获得数据”）时为 unknown，
    /// 不默认放电；方向相关格子在 unknown 时显示“—”。
    enum ChargeDirection { case charging, discharging, unknown }
    var chargeDirection: ChargeDirection {
        switch stateText {
        case "充电中", "已充满": return .charging
        case "未获得数据": return .unknown
        default: return .discharging
        }
    }
    /// 充电中或已充满都算“在充电”（功率流从充电器指向电池）。
    var isCharging: Bool { chargeDirection == .charging }
    /// 充电器节点副标题：充电中“已连接”，方向未知时“未知”，其余“未连接”。
    var chargerSubtitle: String {
        switch chargeDirection {
        case .charging: return "已连接"
        case .unknown: return "未知"
        case .discharging: return "未连接"
        }
    }

    /// 电量条副标题：充电中 → 充满还需；放电中 → 用完还需；方向未知/算不出时不显示。
    var levelSubtitle: String? {
        switch chargeDirection {
        case .charging:
            if let m = minutesTo100 { return "充满还需 \(dxFormatMinutes(m))" }
            return nil
        case .discharging:
            if let m = minutesToEmpty { return "用完还需 \(dxFormatMinutes(m))" }
            return nil
        case .unknown:
            return nil
        }
    }

    var maxCapacityMah: Int? { dxBatteryParseMah(values["电池容量"]) }
    var designCapacityMah: Int? { dxBatteryParseMah(values["设计容量"]) }
    var maxCapacityText: String { values["电池容量"] ?? "未获得数据" }
    var designCapacityText: String { values["设计容量"] ?? "未获得数据" }
    /// 当前容量 / 设计容量（容量对比条的填充比例）。
    var capacityFraction: Double? {
        guard let max = maxCapacityMah, let design = designCapacityMah, design > 0 else { return nil }
        return Double(max) / Double(design)
    }
    var healthText: String { values["电池健康度"] ?? "未获得数据" }
    var healthFraction: Double? { dxBatteryParsePercent(values["电池健康度"]) }
    /// 健康度颜色：≥90% 绿、≥80% 琥珀、<80% 红。
    var healthColor: Color {
        guard let h = healthFraction else { return .secondary }
        if h >= 0.9 { return MWColor.battery }
        if h >= 0.8 { return MWColor.loss }
        return MWColor.danger
    }

    /// 电池温度 °C（"28.5°C" → 28.5；数据层没有单独的原始值接口，
    /// 只能从已格式化的字符串解析——这是唯一来源，不是偷懒）。
    var temperatureCelsius: Double? { dxBatteryParseCelsius(values["电池温度"]) }

    /// 电池电压 V（"4.06 V" → 4.06；数据层 extraBatteryDynamicValues() 提供）。
    var voltageVolts: Double? { dxBatteryParseVolts(values["电池电压"]) }

    /// 电池电流 A（"0.63 A" → 0.63；充电为正、放电为负；数据层提供）。
    var currentAmps: Double? { dxBatteryParseAmps(values["电池电流"]) }

    /// 当前功率标签（"充电功率" 或 "放电功率"；拿不到时 dx1PowerItem 默认给"充电功率"）。
    var powerLabel: String {
        if values["放电功率"] != nil { return "放电功率" }
        return "充电功率"
    }
    var powerWatts: Double? { dxBatteryParseWatts(values[powerLabel]) }
    /// 功率行文字："充电功率 5.2 W" / "放电功率 1.1 W" / "未获得数据"。
    var powerLineText: String {
        let v = values[powerLabel] ?? "未获得数据"
        guard dxBatteryParseWatts(v) != nil else { return v }
        return "\(powerLabel) \(v)"
    }

    /// 入电池功率（充电时）：有值显示瓦数；充电中但拿不到 → 未获得数据；
    /// 放电中 → 放电中；方向未知 → 未获得数据（V2-H20）。
    var chargeInValue: String {
        switch chargeDirection {
        case .charging: return powerWatts.map(dxFormatPowerValue) ?? "—"
        case .discharging, .unknown: return "—"
        }
    }
    var chargeInFootnote: String? {
        switch chargeDirection {
        case .charging: return powerWatts == nil ? "未获得数据" : nil
        case .discharging: return "放电中"
        case .unknown: return "未获得数据"
        }
    }
    /// 放电功率：有值显示瓦数；放电中但拿不到 → 未获得数据；
    /// 充电中 → 充电中；方向未知 → 未获得数据（V2-H20）。
    var dischargeValue: String {
        switch chargeDirection {
        case .discharging: return powerWatts.map(dxFormatPowerValue) ?? "—"
        case .charging, .unknown: return "—"
        }
    }
    var dischargeFootnote: String? {
        switch chargeDirection {
        case .discharging: return powerWatts == nil ? "未获得数据" : nil
        case .charging: return "充电中"
        case .unknown: return "未获得数据"
        }
    }
    /// 分流条模式：充电 → 只画入电池一段；放电 → 整条琥珀；
    /// 无功率或方向未知 → 只有底轨（V2-H20）。
    fileprivate var flowBarMode: MWPowerFlowBarMode {
        guard powerWatts != nil, chargeDirection != .unknown else { return .none }
        return isCharging ? .charging : .discharging
    }

    /// 细节行（与主列表电池组后 6 项同值同顺序）：电池容量、设计容量、
    /// 循环次数、电池温度、充电/放电功率、电池健康度。
    var detailItems: [InfoItem] {
        [
            InfoItem(label: "电池容量", value: values["电池容量"] ?? "未获得数据"),
            InfoItem(label: "设计容量", value: values["设计容量"] ?? "未获得数据"),
            InfoItem(label: "循环次数", value: values["循环次数"] ?? "未获得数据"),
            InfoItem(label: "电池温度", value: values["电池温度"] ?? "未获得数据"),
            InfoItem(label: powerLabel, value: values[powerLabel] ?? "未获得数据"),
            InfoItem(label: "电池健康度", value: values["电池健康度"] ?? "未获得数据")
        ]
    }

    // MARK: - 充满预测（只用电量采样算斜率，不用新传感器）

    /// 电量变化斜率（每秒变化的电量分数）：最近 10 分钟内至少 3 个采样，
    /// 对全部采样点做最小二乘拟合（V2-F11，不只用首尾两点——电量是整数
    /// 百分比，首尾两点在慢充时常不动或跳变 1%，斜率会出不来或乱跳）。
    private var levelSlopePerSecond: Double? {
        let cutoff = Date().addingTimeInterval(-600)
        let samples = levelSamples.filter { $0.date >= cutoff }
        guard samples.count >= 3,
              let t0 = samples.first?.date else { return nil }
        let ts = samples.map { $0.date.timeIntervalSince(t0) }
        let ys = samples.map(\.level)
        let n = Double(samples.count)
        let meanT = ts.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var numerator = 0.0
        var denominator = 0.0
        for (t, y) in zip(ts, ys) {
            numerator += (t - meanT) * (y - meanY)
            denominator += (t - meanT) * (t - meanT)
        }
        guard denominator > 0 else { return nil }
        let slope = numerator / denominator
        guard slope != 0 else { return nil }
        return slope
    }
    /// 充满预测面板只在充电中、电量 <100% 时显示。
    var showForecast: Bool { isCharging && (levelFraction ?? 1) < 1.0 }
    /// 预测出不来时的原因（V2-F11）：1 分钟内电量没动就直说在等下一步进，
    /// 否则是采样还不够两次变化。
    var forecastEmptyReason: String {
        let recent = levelSamples.filter { $0.date >= Date().addingTimeInterval(-60) }
        if recent.count >= 2,
           let first = recent.first, let last = recent.last,
           first.level == last.level {
            return "电量 1 分钟内没动，正在等下一步进"
        }
        return "电量变化两次后开始预测"
    }
    /// 到 80% 还需分钟数（电量 <80% 且在上升时才有）。
    var minutesTo80: Double? {
        guard let slope = levelSlopePerSecond, slope > 0,
              let current = levelFraction, current < 0.8 else { return nil }
        return (0.8 - current) / slope / 60.0
    }
    /// 到 100% 还需分钟数（在上升时才有）：分段算——80% 以前用实测斜率，
    /// 80% 以后斜率 ×0.5（减速系数，V2-F12），脚注写“约略”。
    var minutesTo100: Double? {
        guard let slope = levelSlopePerSecond, slope > 0,
              let current = levelFraction, current < 1.0 else { return nil }
        if current < 0.8 {
            let to80 = (0.8 - current) / slope
            let after80 = 0.2 / (slope * 0.5)
            return (to80 + after80) / 60.0
        }
        return (1.0 - current) / (slope * 0.5) / 60.0
    }
    /// 用完还需分钟数（放电中、电量在下降时才有）。
    var minutesToEmpty: Double? {
        guard let slope = levelSlopePerSecond, slope < 0,
              let current = levelFraction, current > 0 else { return nil }
        return current / (-slope) / 60.0
    }

    // MARK: - 系统热状态（ProcessInfo.thermalState，公开 API）

    var thermalTitle: String {
        switch thermalState {
        case .nominal: return "正常"
        case .fair: return "偏热"
        case .serious: return "过热"
        case .critical: return "严重过热"
        @unknown default: return "未知"
        }
    }
    var thermalColor: Color {
        switch thermalState {
        case .nominal: return MWColor.battery
        case .fair: return MWColor.tempYellow
        case .serious: return MWColor.tempOrange
        case .critical: return MWColor.danger
        @unknown default: return .secondary
        }
    }
    var thermalNote: String {
        switch thermalState {
        case .nominal: return "系统运行正常"
        case .fair: return "性能可能轻微受限"
        case .serious: return "性能可能降低"
        case .critical: return "性能已受限，注意散热"
        @unknown default: return "未知状态"
        }
    }
    /// 严重度 0...1（正常 0.1、偏热 0.35、过热 0.65、严重过热 0.9）。
    var thermalSeverity: Double {
        switch thermalState {
        case .nominal: return 0.1
        case .fair: return 0.35
        case .serious: return 0.65
        case .critical: return 0.9
        @unknown default: return 0
        }
    }

    // MARK: - 本次充电 / 近 3 分钟曲线（会话状态在单例里，只读，V2-F14）

    /// 本次充电累计（单例 BatteryChargeSession，只读）。
    var sessionWh: Double { session.sessionWh }
    var sessionMah: Double { session.sessionMah }
    var sessionPeakWatts: Double { session.sessionPeakWatts }
    var sessionStart: Date? { session.sessionStart }
    var sessionEnd: Date? { session.sessionEnd }
    var hasSession: Bool { session.hasSession }
    /// 功率是否至少拿到过一次采样：一直拿不到时充入/峰值格显示“—”（V2-H21）。
    var hasPowerSample: Bool { session.hasPowerSample }

    /// 本次充电时长文字（从打开页面后开始充电算起；拔掉后停在拔掉那一刻）。
    var sessionDurationText: String {
        guard hasSession, let start = sessionStart else { return "" }
        let end = sessionEnd ?? Date()
        let seconds = end.timeIntervalSince(start)
        if seconds < 60 { return "不到 1 分钟" }
        return dxFormatMinutes(seconds / 60)
    }
    /// 曲线颜色：充电绿、放电琥珀、方向未知灰（V2-H20）。
    var chartColor: Color {
        switch chargeDirection {
        case .charging: return MWColor.battery
        case .discharging: return MWColor.loss
        case .unknown: return .secondary
        }
    }
    /// 曲线图例的方向文字。
    var chartDirectionText: String {
        switch chargeDirection {
        case .charging: return "充电"
        case .discharging: return "放电"
        case .unknown: return "未知"
        }
    }
    /// 曲线 Y 轴范围：下限取 0 或最小值 ×1.25；上限充电时至少 5，
    /// 放电时（全是负值）按 max(1, |minV| × 1.25) 取，不固定 5（V2-H22）。
    var chartYDomain: ClosedRange<Double> {
        let watts = powerSamples.map(\.watts)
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
    /// 背景光晕颜色：热节流红、充电中青、未充电琥珀。
    var glowColor: Color {
        if thermalState == .serious || thermalState == .critical { return MWColor.danger }
        if isCharging { return MWColor.accent }
        return MWColor.loss
    }
}

// MARK: - 功率采样（曲线用，充电为正、放电为负）

private struct PowerSample: Identifiable {
    let id = UUID()
    let date: Date
    let watts: Double
}

// MARK: - MiniWatts 视觉组件（本文件内复刻，iOS 16+ 都能用）

// MARK: 配色（MiniWatts Theme.swift 的 hex，浅/深两套，系统自动切换）

private enum MWColor {
    static let canvasTop = Color(mwLight: 0xF7F9FC, dark: 0x0C1018)
    static let canvas = Color(mwLight: 0xEEF1F6, dark: 0x06070A)
    static let card = Color(mwLight: 0xFFFFFF, dark: 0x14171F)
    static let grid = Color(mwLight: 0x2B3A55, dark: 0x6C8CC7)
    static let accent = Color(mwLight: 0x0086B3, dark: 0x35DFFF)
    static let battery = Color(mwLight: 0x0E9B57, dark: 0x3FE08C)
    static let loss = Color(mwLight: 0xB86A00, dark: 0xFFB443)
    static let danger = Color(mwLight: 0xC5342B, dark: 0xFF6058)
    static let tempBlue = Color(mwLight: 0x2C7BE5, dark: 0x4DA3FF)
    static let tempYellow = Color(mwLight: 0xB08900, dark: 0xF2D14B)
    static let tempOrange = Color(mwLight: 0xB86A00, dark: 0xFFA340)
}

private extension Color {
    /// 浅/深两套 hex 的动态色（UIColor 闭包，iOS 13+ 都支持）。
    init(mwLight light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

/// 温度五档着色：<28 蓝、<34 绿、<39 黄、<44 橙、≥44 红。
private func mwTempColor(_ celsius: Double) -> Color {
    switch celsius {
    case ..<28: return MWColor.tempBlue
    case ..<34: return MWColor.battery
    case ..<39: return MWColor.tempYellow
    case ..<44: return MWColor.tempOrange
    default: return MWColor.danger
    }
}

// MARK: Backdrop 背景（渐变 + 28pt 网格 + 顶部径向光晕）

private struct MWBackdrop: View {
    let glowColor: Color

    var body: some View {
        ZStack {
            LinearGradient(colors: [MWColor.canvasTop, MWColor.canvas], startPoint: .top, endPoint: .bottom)
            // 28pt 间距的细网格线（0.5pt，10% 透明度，光栅化一次）。
            Canvas { context, size in
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += 28
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += 28
                }
                context.stroke(path, with: .color(MWColor.grid), lineWidth: 0.5)
            }
            .opacity(0.1)
            .drawingGroup()
            // 顶部中央径向光晕（页面高度 18% 处，半径 420pt，22% 透明度）。
            GeometryReader { geo in
                Circle()
                    .fill(RadialGradient(gradient: Gradient(colors: [glowColor.opacity(0.22), glowColor.opacity(0)]), center: .center, startRadius: 0, endRadius: 420))
                    .frame(width: 840, height: 840)
                    .position(x: geo.size.width / 2, y: geo.size.height * 0.18)
                    .blendMode(.plusLighter)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: Panel 卡片（圆角 18pt、内边距 16pt、1pt 描边、无阴影）

private struct MWPanel<Content: View>: View {
    let title: String?
    let icon: String?
    let trailing: String?
    let useGlass: Bool
    let content: Content

    init(title: String? = nil, icon: String? = nil, trailing: String? = nil, useGlass: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.trailing = trailing
        self.useGlass = useGlass
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 6) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                    }
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .tracking(0.9)
                        .foregroundColor(.secondary)
                    Spacer()
                    if let trailing {
                        Text(trailing)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
            }
            content
        }
        .padding(16)
        .modifier(MWCardBackground(useGlass: useGlass))
    }
}

/// Panel 的卡片底：玻璃只在 Hero 用（iOS 26+ 真玻璃，低版本系统灰背景回落）；
/// 其余面板是纯色卡片 + 1pt 描边，没有阴影。
private struct MWCardBackground: ViewModifier {
    let useGlass: Bool

    func body(content: Content) -> some View {
        if useGlass {
            content.applyGlassCard()
        } else {
            content
                .background(MWColor.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }
}

// MARK: Metric（小标题 + 大字数字 + 单位 + 可选脚注）

private struct MWMetric: View {
    let caption: String
    let value: String
    let unit: String?
    let color: Color
    let size: CGFloat
    let footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .tracking(0.9)
                .foregroundColor(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
                        .foregroundColor(.secondary)
                }
            }
            if let footnote {
                Text(footnote)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Pill 状态胶囊（11pt 半粗体 + 图标，tint 14% 底、28% 描边）

private struct MWPill: View {
    let icon: String?
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
        .overlay(Capsule().stroke(tint.opacity(0.28), lineWidth: 0.5))
        .foregroundColor(tint)
    }
}

// MARK: FlowRow（Pill 自动换行，iOS 16+ 的 Layout 协议，V2-H18）

/// 一行放不下就换行（MiniWatts 的 FlowRow 写法）；小屏/大字体下 Pill 不溢出。
private struct MWFlowRow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + spacing + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            if x > 0 { x += spacing }
            x += size.width
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: width, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + spacing + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            if x > bounds.minX { x += spacing }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: BarRow（标题 + 副标题 + 右端数字 + 5pt 条）

private struct MWBarRow: View {
    let title: String
    let subtitle: String?
    let value: String
    let valueColor: Color
    let fraction: Double?
    let barColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(valueColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15)).frame(height: 5)
                    if let fraction {
                        Capsule()
                            .fill(barColor)
                            .frame(width: geo.size.width * min(max(fraction, 0), 1), height: 5)
                    }
                }
            }
            .frame(height: 5)
        }
    }
}

// MARK: DetailRow（标签 13pt 灰左、值等宽 12pt 右）

private struct MWDetailRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 6)
    }
}

// MARK: EmptyNote（没数据时说什么，不留空白）

private struct MWEmptyNote: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: PowerRing 刻度（57 根，280°，从 130° 起；大刻度每 7 根）

private struct MWPowerRingTicks: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for i in 0..<57 {
                let degrees = 130.0 + Double(i) * (280.0 / 56.0)
                let radians = degrees * .pi / 180
                let isMajor = i % 7 == 0
                let inner: CGFloat = isMajor ? 105 : 109
                let outer: CGFloat = 114
                let p1 = CGPoint(x: center.x + inner * cos(radians), y: center.y + inner * sin(radians))
                let p2 = CGPoint(x: center.x + outer * cos(radians), y: center.y + outer * sin(radians))
                var path = Path()
                path.move(to: p1)
                path.addLine(to: p2)
                context.stroke(path, with: .color(.primary.opacity(isMajor ? 0.45 : 0.20)), lineWidth: isMajor ? 1.5 : 1)
            }
        }
        .frame(width: 232, height: 232)
    }
}

// MARK: PowerFlowBar 分流条（8pt 高）

private enum MWPowerFlowBarMode {
    case charging
    case discharging
    case none
}

private struct MWPowerFlowBar: View {
    let mode: MWPowerFlowBarMode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15)).frame(height: 8)
                    switch mode {
                    case .charging:
                        Capsule().fill(MWColor.battery).frame(width: geo.size.width, height: 8)
                    case .discharging:
                        Capsule().fill(MWColor.loss).frame(width: geo.size.width, height: 8)
                    case .none:
                        EmptyView()
                    }
                }
            }
            .frame(height: 8)
            Text(caption)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }

    private var caption: String {
        switch mode {
        case .charging:
            return "输入未知、负载未拆分"
        case .discharging:
            return "放电功率全部供系统使用"
        case .none:
            return "未获得数据"
        }
    }
}

// MARK: - 字符串解析（只解析 DeviceInfo 已产出的固定格式；格式不对 = 拿不到 → nil）
//
// V2-H5：先 trimming 再剥单位后缀，别让格式里的空格或地区差异直接搞成 nil。
// 单位后缀允许前面带空格（"28.5 °C" / "28.5°C" 都认）；小数点逗号按地区
// 差异归一成点（"4,06 V" → 4.06），再转 Double。

/// 先去首尾空白，再按顺序剥掉命中的单位后缀（后缀本身可带前导空格），
/// 剥完再去一次空白；没命中任何后缀返回 nil。
private func dxBatteryStripUnit(_ text: String?, _ units: [String]) -> String? {
    guard var s = text?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
    for unit in units {
        if s.hasSuffix(unit) {
            s = String(s.dropLast(unit.count)).trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
    }
    return nil
}

/// 剥后缀后的数字串转 Double：逗号小数点先归一成点。
private func dxBatteryParseDouble(_ text: String?, units: [String]) -> Double? {
    guard let s = dxBatteryStripUnit(text, units) else { return nil }
    return Double(s.replacingOccurrences(of: ",", with: "."))
}

/// "95%" / "95 %" → 0.95
private func dxBatteryParsePercent(_ text: String?) -> Double? {
    guard let n = dxBatteryParseDouble(text, units: ["%"]) else { return nil }
    return n / 100.0
}

/// "3200 mAh" → 3200
private func dxBatteryParseMah(_ text: String?) -> Int? {
    guard let s = dxBatteryStripUnit(text, [" mAh", "mAh"]) else { return nil }
    let normalized = s.replacingOccurrences(of: ",", with: ".")
    if let n = Int(normalized) { return n }
    if let d = Double(normalized) { return Int(d) }
    return nil
}

/// "5.2 W" → 5.2
private func dxBatteryParseWatts(_ text: String?) -> Double? {
    dxBatteryParseDouble(text, units: [" W", "W"])
}

/// "28.5°C" / "28.5 °C" → 28.5
private func dxBatteryParseCelsius(_ text: String?) -> Double? {
    dxBatteryParseDouble(text, units: ["°C"])
}

/// "4.06 V" → 4.06
private func dxBatteryParseVolts(_ text: String?) -> Double? {
    dxBatteryParseDouble(text, units: [" V", "V"])
}

/// "0.63 A" → 0.63；"-0.63 A" → -0.63
private func dxBatteryParseAmps(_ text: String?) -> Double? {
    dxBatteryParseDouble(text, units: [" A", "A"])
}

/// 功率/能量数值格式：<10 两位小数（4.77），≥10 一位小数（21.4）
///（MiniWatts 的 Formatting.watts 规则）。
private func dxFormatPowerValue(_ value: Double) -> String {
    if value < 10 { return String(format: "%.2f", value) }
    return String(format: "%.1f", value)
}

/// 分钟数格式："38 分钟" / "1 小时 12 分钟"。
private func dxFormatMinutes(_ minutes: Double) -> String {
    let total = max(0, Int(minutes.rounded()))
    if total < 60 { return "\(total) 分钟" }
    return "\(total / 60) 小时 \(total % 60) 分钟"
}

/// 若干分钟后的时刻："21:30"。
private func dxClockTime(afterMinutes minutes: Double) -> String {
    let date = Date().addingTimeInterval(minutes * 60)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm"
    return formatter.string(from: date)
}

// MARK: - 预览

struct BatteryDetailView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            BatteryDetailView(liveRefreshEnabled: .constant(true))
        }
    }
}
