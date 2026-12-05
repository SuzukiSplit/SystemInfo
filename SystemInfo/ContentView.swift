import SwiftUI
import UIKit

// MARK: - 主界面（MiniWatts 式 5 标签）
//
// 原先是单屏系统信息列表；2026-11-29 换成 MiniWatts 的 5 标签布局：
// 电源（就是原来的电池详情页，9 段全在里面，不再另设详情页入口）、
// 温度、充电器、设备（原来 12 组里的 11 组，电池组除外，电池在电源标签）、
// 历史。
// Erosion-CN 配置页已删，这次的新 TabView 是 5 个 MiniWatts 标签，
// 不是原来那个“信息/配置”两标签。
// 每个标签有自己的 NavigationStack（大标题）；分享按钮在每个标签的
// 工具栏里（ShareButton，各标签共用）；实时刷新开关在电源标签顶部。
// iOS 16 用老式 .tabItem；iOS 26+ 编译后底栏自动是悬浮玻璃胶囊外观
//（MiniWatts 同款，不用自己画）。

struct ContentView: View {
    @StateObject private var viewModel = SystemInfoViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            NavigationStack {
                BatteryDetailView(liveRefreshEnabled: $viewModel.liveRefreshEnabled)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareButton(viewModel: viewModel)
                }
            }
            .tabItem {
                Label("电源", systemImage: "bolt.fill")
            }
            NavigationStack {
                ThermalTabView(liveRefreshEnabled: $viewModel.liveRefreshEnabled, shareViewModel: viewModel)
            }
            .tabItem {
                Label("温度", systemImage: "thermometer.medium")
            }
            NavigationStack {
                AdapterTabView(liveRefreshEnabled: $viewModel.liveRefreshEnabled, shareViewModel: viewModel)
            }
            .tabItem {
                Label("充电器", systemImage: "powerplug.fill")
            }
            DevicesTabView(viewModel: viewModel)
                .tabItem {
                    Label("设备", systemImage: "square.stack.3d.up.fill")
                }
            HistoryTabView(shareViewModel: viewModel)
                .tabItem {
                    Label("历史", systemImage: "chart.xyaxis.line")
                }
        }
        .task {
            await viewModel.refresh()
        }
        // H2：App 进后台时暂停 2 秒定时器。
        // 原先定时器伴随 App 整个生命周期，传感器 5 秒闲置停表永远不成立，
        // CoreMotion 只要 App 开着就一直在采（费电、持续采运动数据）。
        .onChange(of: scenePhase) { phase in
            viewModel.isAppActive = (phase == .active)
        }
        // 全面液态玻璃化（2026-12-06）：iOS 26 以下给底栏加磨砂背景；
        // iOS 26+ 不动它，编译后底栏自动是悬浮玻璃胶囊外观。
        .applyGlassTabBar()
    }
}

// MARK: - 设备标签（原来主列表的 12 组，电池组除外）
//
// 分组和顺序与原来一模一样（设备、存储、内存、网络、屏幕、传感器、
// CPU、系统、音频、蓝牙、已安装 App），只是电池组不在这里——
// 电池在电源标签。分组本身不动，只是不渲染“电池”那一组。

struct DevicesTabView: View {
    @ObservedObject var viewModel: SystemInfoViewModel

    var body: some View {
        NavigationStack {
            Group {
                // 首次加载还没拿到数据时显示加载占位，不是一片空白列表（H7）。
                // 空态下没有 List，.refreshable 挂不上来，所以给一个重试按钮（H23）：
                // 首次 collectAll() 卡住时用户能手动触发重刷，不用等或杀进程。
                if viewModel.sections.isEmpty {
                    VStack {
                        Spacer()
                        ProgressView("正在加载系统信息…")
                        Button("重试") {
                            Task { await viewModel.refresh() }
                        }
                        .padding(.top, 12)
                        Spacer()
                    }
                } else {
                    List {
                        ForEach(viewModel.sections.filter { $0.title != "电池" }) { section in
                            Section(header: Text(section.title)) {
                                ForEach(section.items) { item in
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
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await viewModel.refresh()
                    }
                }
            }
            .navigationTitle("设备")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareButton(viewModel: viewModel)
                }
            }
        }
    }
}

// MARK: - 一键复制/分享按钮（5 个标签共用）

/// 点一下：先把全部信息复制到剪贴板，再弹出系统分享框。
/// 复制的文本取当前 sections，实时刷新开着时就是最新值。
/// 每个标签各放一个实例（sheet 状态各管各的，不共用）。
struct ShareButton: View {
    @ObservedObject var viewModel: SystemInfoViewModel
    @State private var showShareSheet = false

    var body: some View {
        Button(action: shareAll) {
            Image(systemName: "square.and.arrow.up")
        }
        .accessibilityLabel("复制并分享")
        .applyGlassButtonStyle()
        .sheet(isPresented: $showShareSheet) {
            ActivityView(activityItems: [viewModel.shareText])
        }
    }

    private func shareAll() {
        let text = viewModel.shareText
        UIPasteboard.general.string = text
        showShareSheet = true
    }
}

// MARK: - ViewModel（后台线程读信息，主线程刷新界面）

@MainActor
final class SystemInfoViewModel: ObservableObject {
    @Published var sections: [InfoSection] = []
    /// 实时刷新开关，默认开；关掉就只手动下拉刷新
    @Published var liveRefreshEnabled = true
    /// App 是否在前台活跃（进后台时为 false，定时器暂停，H2）
    var isAppActive = true
    private var liveRefreshTask: Task<Void, Never>?

    init() {
        // 2 秒定时器：只刷动态值，静态值不动
        // 做法参考 tobecrazy/Arithmetic 的 SystemInfoManager
        // （1 秒 Timer + 静态只读一次、动态定时刷），这里改成 2 秒，
        // 并用开关控制，关掉时不刷、只手动下拉刷新。
        // App 进后台时也暂停（H2）：不暂停的话传感器
        // 5 秒闲置停表永远不成立，CoreMotion 一直在采。
        liveRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.liveRefreshEnabled && self.isAppActive {
                    await self.refreshDynamic()
                }
            }
        }
    }

    deinit {
        liveRefreshTask?.cancel()
    }

    /// 供复制/分享的格式化文本（取当前 sections，实时刷新开着时就是最新值）
    var shareText: String {
        DeviceInfo.formattedText(sections: sections)
    }

    /// 重新读取一次全部信息（网络检测最多等 2 秒，在后台线程做）
    func refresh() async {
        let sections = await Task.detached(priority: .userInitiated) {
            DeviceInfo.collectAll()
        }.value
        self.sections = sections
    }

    /// 只刷新动态值（定时刷新用），静态值不动；
    /// 按组名 + 标签名合并到现有 sections 里，找不到的跳过
    func refreshDynamic() async {
        let values = await Task.detached(priority: .utility) {
            DeviceInfo.collectDynamic()
        }.value
        for v in values {
            if let sIdx = sections.firstIndex(where: { $0.title == v.section }),
               let iIdx = sections[sIdx].items.firstIndex(where: { $0.label == v.label }) {
                sections[sIdx].items[iIdx].value = v.value
            } else if v.label == "充电功率" || v.label == "放电功率" {
                // 充/放电功率行：标签会随插拔切换（充电功率 ↔ 放电功率），
                // 按新标签找不到时，按旧标签找，找到就整行换掉（标签和值一起换；
                // InfoItem.label 是 let，只能整行替换）。
                let otherLabel = v.label == "充电功率" ? "放电功率" : "充电功率"
                if let sIdx = sections.firstIndex(where: { $0.title == v.section }),
                   let iIdx = sections[sIdx].items.firstIndex(where: { $0.label == otherLabel }) {
                    sections[sIdx].items[iIdx] = InfoItem(label: v.label, value: v.value)
                }
            }
        }
    }
}

// MARK: - 系统分享框（UIActivityViewController 的 SwiftUI 封装）

struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 预览

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
