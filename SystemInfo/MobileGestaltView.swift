import SwiftUI
import UIKit

// MARK: - 系统配置（MobileGestalt）页面
//
// 做法参考 Kianuni/Erosion-CN 的 GestaltView（分组列表 + 点进详情改值），
// 用自己的代码实现。本页不参与主界面的“一键复制/分享”文本，
// 也不参与实时刷新（实时刷新只刷原来六组信息）。

struct MobileGestaltView: View {
    @StateObject private var store = MobileGestaltStore()
    @State private var searchText = ""
    @State private var selectedItem: MGItem?
    @State private var showAddCustomKey = false
    @State private var showRestoreAllConfirm = false
    @State private var showRebuildConfirm = false
    @State private var resultMessage: String?
    @State private var showResult = false

    /// 搜索过滤：按中文名或键名匹配
    private var filteredItems: [MGItem] {
        let all = store.allItems
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        let lower = query.lowercased()
        return all.filter {
            $0.displayName.lowercased().contains(lower)
                || $0.key.lowercased().contains(lower)
        }
    }

    /// 按分组排好的过滤结果（分组顺序固定）
    private var groupedItems: [(category: String, items: [MGItem])] {
        var groups: [(String, [MGItem])] = []
        for category in MGKeyCatalog.categories {
            let items = filteredItems.filter { $0.category == category }
            if !items.isEmpty {
                groups.append((category, items))
            }
        }
        // 自定义键归到“自定义”组
        let custom = filteredItems.filter { $0.category == "自定义" }
        if !custom.isEmpty {
            groups.append(("自定义", custom))
        }
        return groups
    }

    /// 原厂备份状态文案（F6）：三档。
    /// “已有（校验通过）”= 文件在且 SHA-256 对得上；
    /// “已有（未校验）”= 文件在、但 SHA 文件缺失（老备份），恢复仍可用；
    /// “暂无”= 没有备份文件。
    private var backupStatusText: String {
        if store.backupExists {
            return "已有（校验通过）"
        } else if store.backupFileExists {
            return "已有（未校验）"
        } else {
            return "暂无"
        }
    }

    var body: some View {
        List {
            // 状态卡片
            Section {
                HStack {
                    Text("访问状态")
                    Spacer()
                    Text(store.access.rawValue)
                        .foregroundColor(store.access == .readWrite ? .green : .secondary)
                }
                Text(store.accessDetail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                HStack {
                    Text("原厂备份")
                    Spacer()
                    // F6：备份状态分三档。backupExists 要求 SHA-256 也通过；
                    // 老备份没有 SHA 文件时文件本身仍在（backupFileExists），
                    // 显示“已有（未校验）”而不是“暂无”，恢复仍可用。
                    Text(backupStatusText)
                        .foregroundColor(store.backupExists ? .green : .secondary)
                }
            } header: {
                Text("状态")
            } footer: {
                Text("改完请重启手机生效。只改认识的键，改前请记下原值。")
            }

            // 风险提示
            Section {
                Text("修改系统底层配置有风险，改错可能导致功能异常甚至无法开机。只改认识的键，改前请记下原值；第一次修改前会自动备份原厂文件。")
                    .font(.footnote)
                    .foregroundColor(.orange)
            } header: {
                Text("风险提示")
            }

            // 键列表（按分组）
            ForEach(groupedItems, id: \.category) { group in
                Section(header: Text(group.category)) {
                    ForEach(group.items) { item in
                        Button {
                            selectedItem = item
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayName)
                                        .foregroundColor(.primary)
                                    Text(item.key)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(store.displayValue(forKey: item.key))
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.trailing)
                                    .lineLimit(2)
                                if item.readOnly {
                                    Text("只读")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if item.category == "自定义" {
                                Button(role: .destructive) {
                                    store.removeCustomKey(item)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }

            // 自定义键
            Section {
                Button("添加自定义键") {
                    showAddCustomKey = true
                }
            } footer: {
                Text("自定义键只加进列表，点进去再设置值。危险键（射频校准、CacheData 槽位等）会被拦截，写不进去。")
            }

            // 恢复
            Section {
                Button("恢复全部原厂备份") {
                    showRestoreAllConfirm = true
                }
                .disabled(!store.backupFileExists || store.access != .readWrite)
                Button("重建系统纯净缓存", role: .destructive) {
                    showRebuildConfirm = true
                }
                .disabled(store.access != .readWrite)
            } header: {
                Text("恢复")
            } footer: {
                Text("恢复全部原厂备份会把系统缓存写回第一次备份时的状态，并交叉核对系统版本、CacheUUID、CacheData 长度、机型，不一致就拒绝写入。重建系统纯净缓存会删掉当前系统缓存，重启后由系统从硬件重新生成原厂参数，是备份损坏时的最后手段。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("系统配置")
        .searchable(text: $searchText, prompt: "搜索键名或中文名")
        .task {
            await store.refresh()
        }
        .sheet(item: $selectedItem) { item in
            MGKeyDetailView(item: item, store: store)
        }
        .sheet(isPresented: $showAddCustomKey) {
            MGAddCustomKeyView(store: store)
        }
        .alert("恢复全部原厂备份", isPresented: $showRestoreAllConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认恢复", role: .destructive) {
                Task {
                    let res = await store.restoreAllFromBackup()
                    resultMessage = res.1
                    showResult = true
                }
            }
        } message: {
            Text("即将把系统缓存写回原厂备份，并交叉核对系统版本、CacheUUID、CacheData 长度、机型。恢复后请重启手机。")
        }
        .alert("重建系统纯净缓存", isPresented: $showRebuildConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认重建", role: .destructive) {
                Task {
                    let res = await store.rebuildCleanCache()
                    resultMessage = res.1
                    showResult = true
                }
            }
        } message: {
            Text("将归档当前备份并删除系统缓存文件，重启后系统会从硬件重新生成原厂参数。请立即重启手机。")
        }
        .alert("操作结果", isPresented: $showResult) {
            Button("好", role: .cancel) {}
        } message: {
            Text(resultMessage ?? "")
        }
    }
}

// MARK: - 键详情 / 编辑页

struct MGKeyDetailView: View {
    let item: MGItem
    @ObservedObject var store: MobileGestaltStore
    @Environment(\.dismiss) private var dismiss

    @State private var boolValue: Bool
    @State private var stringValue: String
    @State private var showSaveConfirm = false
    @State private var showRestoreConfirm = false
    @State private var resultMessage: String?
    @State private var showResult = false

    init(item: MGItem, store: MobileGestaltStore) {
        self.item = item
        self.store = store
        // 初始值：优先缓存文件里的值，其次实时查询值
        let fileVal = store.fileValue(forKey: item.key)
        let liveVal = store.liveValue(forKey: item.key)
        let raw: Any? = fileVal ?? liveVal
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            _boolValue = State(initialValue: num.boolValue)
        } else if let num = raw as? NSNumber {
            _boolValue = State(initialValue: num.boolValue)
        } else {
            _boolValue = State(initialValue: false)
        }
        if let str = raw as? String {
            _stringValue = State(initialValue: str)
        } else {
            _stringValue = State(initialValue: "")
        }
    }

    /// 原值（原厂备份里的值），确认框里显示给用户
    private var originalText: String {
        mgFormatValue(store.originalValue(forKey: item.key))
    }

    /// 当前值（实时查询优先）
    private var currentText: String {
        store.displayValue(forKey: item.key)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("键名")
                        Spacer()
                        Text(item.key)
                            .foregroundColor(.secondary)
                            .font(.caption)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("类型")
                        Spacer()
                        Text(item.kind == .bool ? "布尔 (Bool)" : "字符串 (String)")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("实时值")
                        Spacer()
                        Text(mgFormatValue(store.liveValue(forKey: item.key)))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("缓存文件值")
                        Spacer()
                        Text(mgFormatValue(store.fileValue(forKey: item.key)))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("原厂值")
                        Spacer()
                        Text(originalText)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text(item.displayName)
                } footer: {
                    Text("实时值是系统现在实际返回的值；缓存文件值是系统缓存文件里的值。改完要重启手机，实时值才会跟着变。")
                }

                if let warning = item.warning {
                    Section {
                        Text(warning)
                            .font(.footnote)
                            .foregroundColor(.orange)
                    } header: {
                        Text("注意")
                    }
                }

                if !item.readOnly {
                    Section {
                        if item.kind == .bool {
                            Toggle("开启", isOn: $boolValue)
                        } else {
                            TextField("新值", text: $stringValue)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                    } header: {
                        Text("修改")
                    } footer: {
                        Text("改错可能导致系统异常，改前请确认。建议先记下原值：\(originalText)")
                    }

                    Section {
                        Button("保存修改") {
                            showSaveConfirm = true
                        }
                        .disabled(store.access != .readWrite || store.isBusy)
                        Button("恢复原值") {
                            showRestoreConfirm = true
                        }
                        // F7：没有原厂备份时禁用——原先不检查，备份里没有这个键时
                        // restoreKey 会走删除分支，按钮文案却是“恢复原值”，实际是删除。
                        .disabled(store.access != .readWrite || store.isBusy || !store.backupFileExists)
                    } footer: {
                        if store.access != .readWrite {
                            Text("当前无法写入：\(store.accessDetail)")
                        } else if !store.backupFileExists {
                            Text("没有原厂备份，无法恢复原值。")
                        }
                    }
                } else {
                    Section {
                        Text("这个键只读，不提供修改。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(item.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("确认修改", isPresented: $showSaveConfirm) {
                Button("取消", role: .cancel) {}
                Button("确认修改", role: .destructive) {
                    Task {
                        let newValue: Any = item.kind == .bool ? NSNumber(value: boolValue) : stringValue
                        let res = await store.setValue(newValue, forKey: item.key)
                        resultMessage = res.1
                        showResult = true
                    }
                }
            } message: {
                let newText = item.kind == .bool ? (boolValue ? "true" : "false") : stringValue
                Text("将“\(item.displayName)”改成 \(newText)。\n原值：\(originalText)\n当前值：\(currentText)\n\n改错可能导致系统异常，改前请确认。改完请重启手机生效。")
            }
            .alert("恢复原值", isPresented: $showRestoreConfirm) {
                Button("取消", role: .cancel) {}
                Button("确认恢复", role: .destructive) {
                    Task {
                        let res = await store.restoreKey(item.key)
                        resultMessage = res.1
                        showResult = true
                    }
                }
            } message: {
                // F7：备份里没有这个键时，恢复 = 删除这个键（restoreKey 的 removeObject 分支）。
                // 原先弹窗只写“恢复成原厂备份里的值：（不存在 / 已移除）”，用户看不出是删除。
                if store.originalValue(forKey: item.key) == nil {
                    Text("原厂备份里没有“\(item.displayName)”这个键。确认后将删除系统缓存里的这个键，让系统恢复默认行为。恢复后请重启手机生效。")
                } else {
                    Text("将“\(item.displayName)”恢复成原厂备份里的值：\(originalText)。恢复后请重启手机生效。")
                }
            }
            .alert("操作结果", isPresented: $showResult) {
                Button("好", role: .cancel) {}
            } message: {
                Text(resultMessage ?? "")
            }
        }
    }
}

// MARK: - 添加自定义键

struct MGAddCustomKeyView: View {
    @ObservedObject var store: MobileGestaltStore
    @Environment(\.dismiss) private var dismiss

    @State private var keyText = ""
    @State private var nameText = ""
    @State private var kind: MGValueKind = .bool
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("键名（如 h63QSdBCiT/z0WU6rdQv6Q）", text: $keyText)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("中文名（如 地区代码）", text: $nameText)
                    Picker("类型", selection: $kind) {
                        Text("布尔 (Bool)").tag(MGValueKind.bool)
                        Text("字符串 (String)").tag(MGValueKind.string)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("自定义键")
                } footer: {
                    Text("添加后点进去再设置值。危险键（射频校准、CacheData 槽位等）会被拦截，写不进去。")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    Button("添加") {
                        let key = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let name = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty else {
                            errorMessage = "键名不能为空。"
                            return
                        }
                        guard !name.isEmpty else {
                            errorMessage = "中文名不能为空。"
                            return
                        }
                        if let reason = MGKeyCatalog.blockedReason(forKey: key) {
                            errorMessage = "已拦截危险键：\(reason)"
                            return
                        }
                        if store.allItems.contains(where: { $0.key == key }) {
                            errorMessage = "这个键已经在列表里了。"
                            return
                        }
                        store.addCustomKey(MGItem(key: key, displayName: name, category: "自定义", kind: kind))
                        dismiss()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("添加自定义键")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 预览

struct MobileGestaltView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack {
            MobileGestaltView()
        }
    }
}
