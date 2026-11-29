import SwiftUI

// MARK: - 电池详情页（方案 A：主列表点进详情页）
//
// 版式参考开源项目（见 LAYOUT_RESEARCH.md）：
// - 顶部大字电量 + 健康度：coconutBattery 的“上半页大字电量 + 健康度”
// - “当前 vs 设计”对照：coconutBattery 的左右对照 + Phosphor 的并排对比条
// - 功率流向图：BattGUI 的 PowerFlowView（充电器 → 电池 → 系统），
//   箭头方向随充放电切换；本 App 有充/放电功率，正好能画。
//
// 数据：全部复用 DeviceInfo.collectDynamic() 的电池项（2 秒刷新），
// 不重写取值逻辑、不直接调 IOKit。数值从已格式化的字符串里解析
// （"95%"、"3200 mAh"、"5.2 W"、"28.5°C"、"123 次"），解析失败
// 就是拿不到（"未获得数据"），按显示文案规则原样显示，不编假数据。
// 液态玻璃只加在顶部电量卡片（控件层），信息行保持系统默认样式，
// 全部用 GlassStyle.swift 的 helper（内部已包 #available(iOS 26, *)）。

struct BatteryDetailView: View {
    @StateObject private var viewModel = BatteryDetailViewModel()
    @Environment(\.scenePhase) private var scenePhase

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
                VStack(spacing: 0) {
                    // 顶部电量卡片：玻璃卡片，放在列表上方（同主列表开关卡片的做法；
                    // 玻璃不能直接加在 List 行上，会跟行内边距/分隔线错开）。
                    GlassEffectContainerIfAvailable {
                        topCard
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }

                    List {
                        Section("容量对照") {
                            capacitySection
                        }
                        Section("功率流") {
                            powerFlowSection
                        }
                        Section("电池详情") {
                            detailRows
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await viewModel.refresh()
                    }
                }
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

    // MARK: - 顶部大电量卡片

    private var topCard: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 10)
                    .frame(width: 120, height: 120)
                if let fraction = viewModel.levelFraction {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(viewModel.isCharging ? Color.green : Color.blue,
                                style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 120, height: 120)
                }
                if viewModel.levelFraction != nil {
                    Text(viewModel.levelText)
                        .font(.system(size: 34, weight: .bold))
                } else {
                    Text("未获得数据")
                        .font(.headline)
                        .foregroundColor(.secondary)
                }
            }
            Text(viewModel.stateText)
                .font(.headline)
                .foregroundColor(.secondary)
            Text(viewModel.powerLineText)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .applyGlassCard()
    }

    // MARK: - 容量对照（coconutBattery 式“当前 vs 设计”）

    private var capacitySection: some View {
        Group {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("当前容量")
                    Spacer()
                    Text(viewModel.maxCapacityText)
                        .foregroundColor(.secondary)
                }
                capacityBar(fraction: viewModel.capacityFraction, color: .blue)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("设计容量")
                    Spacer()
                    Text(viewModel.designCapacityText)
                        .foregroundColor(.secondary)
                }
                // 设计容量是满格参照，条永远满格。
                capacityBar(fraction: viewModel.designCapacityMah != nil ? 1.0 : nil,
                            color: .secondary)
            }
            HStack {
                Text("电池健康度")
                Spacer()
                Text(viewModel.healthText)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// 容量对比条：灰色底轨 + 按比例填充的彩色条；拿不到数据时只留底轨。
    private func capacityBar(fraction: Double?, color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.2))
                    .frame(height: 8)
                if let fraction {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color)
                        .frame(width: max(0, geo.size.width * min(fraction, 1.0)), height: 8)
                }
            }
        }
        .frame(height: 8)
    }

    // MARK: - 功率流（BattGUI 式：充电器 → 电池 → 系统）

    private var powerFlowSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                flowNode(icon: "powerplug.fill", title: "充电器",
                         subtitle: viewModel.isCharging ? "已连接" : "未连接",
                         active: viewModel.isCharging)
                flowArrow(active: viewModel.isCharging && viewModel.powerWatts != nil)
                flowNode(icon: "battery.100", title: "电池", subtitle: nil, active: true)
                flowArrow(active: !viewModel.isCharging && viewModel.powerWatts != nil)
                flowNode(icon: "cpu", title: "系统", subtitle: nil,
                         active: !viewModel.isCharging && viewModel.powerWatts != nil)
            }
            Text(viewModel.powerLineText)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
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

    // MARK: - 电池细节行（与主列表电池组后 6 项同值同顺序）

    private var detailRows: some View {
        ForEach(viewModel.detailItems) { item in
            HStack {
                Text(item.label)
                Spacer()
                Text(item.value)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

// MARK: - ViewModel（后台线程读电池动态值，主线程刷新界面）

@MainActor
final class BatteryDetailViewModel: ObservableObject {
    /// 电池组动态值（label → value），只取 collectDynamic() 里 section == "电池" 的项。
    @Published var values: [String: String] = [:]
    /// App 是否在前台活跃（进后台时为 false，定时器暂停，H2）。
    var isAppActive = true
    private var refreshTask: Task<Void, Never>?

    init() {
        // 2 秒定时器：只刷电池动态值（同主列表的节奏）。
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.isAppActive {
                    await self.refresh()
                }
            }
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    /// 读一次电池动态值：collectDynamic() 后台算，取电池组 8 项合并进 values。
    /// 充/放电功率的 label 会随插拔切换，新标签来了就清掉旧标签，避免两行并存
    ///（同主列表 refreshDynamic 里的处理）。
    func refresh() async {
        let all = await Task.detached(priority: .utility) {
            DeviceInfo.collectDynamic()
        }.value
        for v in all where v.section == "电池" {
            if v.label == "充电功率" { values.removeValue(forKey: "放电功率") }
            if v.label == "放电功率" { values.removeValue(forKey: "充电功率") }
            values[v.label] = v.value
        }
    }

    // MARK: - 派生值（从已格式化的字符串里解析；解析失败 = 拿不到 → nil）

    /// 电量 0...1（"95%" → 0.95；"未获得数据" → nil）。
    var levelFraction: Double? { dxBatteryParsePercent(values["电量"]) }
    var levelText: String { values["电量"] ?? "未获得数据" }
    var stateText: String { values["充电状态"] ?? "未获得数据" }
    /// 充电中或已充满都算“在充电”（功率流从充电器指向电池）。
    var isCharging: Bool { stateText == "充电中" || stateText == "已充满" }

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
}

// MARK: - 字符串解析（只解析 DeviceInfo 已产出的固定格式；格式不对 = 拿不到 → nil）

/// "95%" → 0.95
private func dxBatteryParsePercent(_ text: String?) -> Double? {
    guard let text, text.hasSuffix("%"),
          let n = Double(text.dropLast()) else { return nil }
    return n / 100.0
}

/// "3200 mAh" → 3200
private func dxBatteryParseMah(_ text: String?) -> Int? {
    guard let text, text.hasSuffix(" mAh") else { return nil }
    return Int(text.dropLast(4))
}

/// "5.2 W" → 5.2
private func dxBatteryParseWatts(_ text: String?) -> Double? {
    guard let text, text.hasSuffix(" W") else { return nil }
    return Double(text.dropLast(2))
}

// MARK: - 预览

struct BatteryDetailView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            BatteryDetailView()
        }
    }
}
