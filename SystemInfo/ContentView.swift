import SwiftUI
import UIKit

// MARK: - 主界面（单屏：系统信息列表）
//
// 原先有两个标签页（“信息”/“配置”），“配置”是 MobileGestalt 页面
// （做法参考 Erosion-CN）；2026-11-29 Suzuki 决定把 Erosion-CN 的功能
// 全删掉，于是 TabView 整个拿掉，回到单屏——只有系统信息列表。

struct ContentView: View {
    @StateObject private var viewModel = SystemInfoViewModel()
    @State private var showShareSheet = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            // 多个玻璃元素放进同一个容器，iOS 26+ 渲染、融合一致；
            // iOS 16–25 容器原样返回内容，列表外观不变。
            GlassEffectContainerIfAvailable {
            VStack(spacing: 0) {
                // 实时刷新开关：单独的玻璃卡片，放在列表上方。
                // 不能把玻璃直接加在 List 行上：List 行的内边距和分隔线
                // 会跟玻璃背景错开，iOS 27 上开关和文字对不齐、分隔线
                // 透过玻璃划过文字（截图里“实时刷新”那道横线就是它）。
                HStack {
                    Text("实时刷新")
                    Spacer()
                    Toggle("", isOn: $viewModel.liveRefreshEnabled)
                        .labelsHidden()
                        .accessibilityLabel("实时刷新")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .applyGlassCard()
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Text("打开后每 2 秒自动更新 CPU、电池、内存等动态信息")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)

                // 首次加载还没拿到数据时显示加载占位，不是一片空白列表（H7）。
                // 空态下没有 List，.refreshable 挂不上来，所以给一个重试按钮（H23）：
                // 首次 collectAll() 卡住时用户能手动触发重刷，不用等或杀进程。
                if viewModel.sections.isEmpty {
                    Spacer()
                    ProgressView("正在加载系统信息…")
                    Button("重试") {
                        Task { await viewModel.refresh() }
                    }
                    .padding(.top, 12)
                    Spacer()
                } else {
                    List {
                        ForEach(viewModel.sections) { section in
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
                                // 电池组末尾入口：点进独立电池详情页
                                // （容量对照 + 功率流 + 全部电池细节）。
                                // NavigationLink 在 List 里自带 chevron，不用另画。
                                if section.title == "电池" {
                                    NavigationLink(destination: BatteryDetailView(liveRefreshEnabled: $viewModel.liveRefreshEnabled)) {
                                        Text("电池详情")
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
            .navigationTitle("系统信息")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: shareAll) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("复制并分享")
                    .applyGlassButtonStyle()
                }
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityView(activityItems: [viewModel.shareText])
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
            } // GlassEffectContainerIfAvailable
        }
    }

    /// 一键复制/分享：先把全部信息复制到剪贴板，再弹出系统分享框
    /// 复制的文本取当前 sections，实时刷新开着时就是最新值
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
