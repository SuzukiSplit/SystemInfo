import SwiftUI
import UIKit

// MARK: - 主界面（两个标签页）
//
// iOS 18+ 用新的 Tab(...) 写法，才能拿到 iOS 26 完整的悬浮玻璃底栏；
// iOS 16–17 走老式的 .tabItem，底栏是系统默认样式（不悬浮、不是玻璃）。
// 底栏收起行为 .tabBarMinimizeBehavior(.onScrollDown) 只在 iOS 26+ 生效，
// iPhone 上往下滚就收起、往回滚就展开。

struct ContentView: View {
    @ViewBuilder
    var body: some View {
        if #available(iOS 18, *) {
            modernTabView
        } else {
            legacyTabView
        }
    }

    /// iOS 18+：新 Tab 写法。iOS 26 上底栏自动是悬浮玻璃胶囊，
    /// 不用手写悬浮逻辑；往下滚收起、往回滚展开。
    @available(iOS 18, *)
    private var modernTabView: some View {
        TabView {
            Tab("信息", systemImage: "info.circle") {
                InfoTabView()
            }
            Tab("配置", systemImage: "gearshape.2") {
                NavigationStack {
                    MobileGestaltView()
                }
            }
        }
        .tabBarMinimizeBehaviorIfAvailable()
    }

    /// iOS 16–17：老式 .tabItem，系统默认底栏（不悬浮、不是玻璃）。
    private var legacyTabView: some View {
        TabView {
            InfoTabView()
                .tabItem { Label("信息", systemImage: "info.circle") }
            NavigationStack {
                MobileGestaltView()
            }
            .tabItem { Label("配置", systemImage: "gearshape.2") }
        }
    }
}

// MARK: - “信息”标签页（原来的系统信息主列表）

struct InfoTabView: View {
    @StateObject private var viewModel = SystemInfoViewModel()
    @State private var showShareSheet = false

    var body: some View {
        NavigationStack {
            // 多个玻璃元素放进同一个容器，iOS 26+ 渲染、融合一致；
            // iOS 16–25 容器原样返回内容，列表外观不变。
            GlassEffectContainerIfAvailable {
            List {
                Section {
                    Toggle("实时刷新", isOn: $viewModel.liveRefreshEnabled)
                        .applyGlassCard()
                } footer: {
                    Text("打开后每 2 秒自动更新 CPU、电池、内存等动态信息")
                }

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
                    }
                }
            }
            .listStyle(.insetGrouped)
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
            .refreshable {
                await viewModel.refresh()
            }
            .sheet(isPresented: $showShareSheet) {
                ActivityView(activityItems: [viewModel.shareText])
            }
            .task {
                await viewModel.refresh()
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
    private var liveRefreshTask: Task<Void, Never>?

    init() {
        // 2 秒定时器：只刷动态值，静态值不动
        // 做法参考 tobecrazy/Arithmetic 的 SystemInfoManager
        // （1 秒 Timer + 静态只读一次、动态定时刷），这里改成 2 秒，
        // 并用开关控制，关掉时不刷、只手动下拉刷新。
        liveRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.liveRefreshEnabled {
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
