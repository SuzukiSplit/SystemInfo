import Foundation
import Darwin

// MARK: - 已安装 App
//
// 三条路依次尝试，拿到哪条用哪条：
//   1. LSApplicationWorkspace（私有接口，dlopen + dlsym 取 objc_getClass）
//   2. 目录枚举（越狱环境）：/Applications（系统 App）+
//      /var/containers/Bundle/Application（用户 App）
//   3. 都拿不到：只返回一项“状态：需要越狱才能查看”
// 拿不到的项一律返回“未获得数据”，绝不崩溃、绝不编假数据。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、但能用 →“未获得数据”；
// “不可用”只留给真正没有这项能力/接口的情况。
// 只用 iOS 16 能用的 API。本文件所有辅助都以 dx5 开头，避免和其他文件重名。

/// 一个 App 的最小信息（内部用，不对外暴露）
private struct dx5InstalledApp {
    let name: String?       // 显示名，拿不到为 nil（展示时用 Bundle ID 代替）
    let bundleID: String    // 去重键
    let bundleURL: URL?     // 拿不到为 nil（大小记“未获得数据”，App 仍列出）
    let size: Int64?        // bundle 目录累加字节数，算不出为 nil
    let sizeIsApproximate: Bool // true = 大小是超限/溢出时的部分和，显示时加“约”（H14）
}

/// objc_getClass 的 C 函数签名（经 dlsym 取得）
private typealias dx5ObjcGetClassFunction = @convention(c) (UnsafePointer<CChar>) -> AnyClass?

extension DeviceInfo {

    /// 已安装 App 分组，标题一字不差是“已安装 App”。
    /// 去重（按 Bundle ID）后按大小从大到小排序，取前 20 个；
    /// 第一项是“共安装 X 个 App”（X 为去重后的总数，不是 20）。
    static func installedAppsSection() -> InfoSection {
        if let apps = dx5AppsFromLSApplicationWorkspace(), !apps.isEmpty {
            return dx5BuildInstalledAppsSection(from: apps)
        }
        if let apps = dx5AppsFromDirectories(), !apps.isEmpty {
            return dx5BuildInstalledAppsSection(from: apps)
        }
        return InfoSection(title: "已安装 App", items: [
            InfoItem(label: "状态", value: "需要越狱才能查看")
        ])
    }

    // MARK: - 第一条路：LSApplicationWorkspace（私有接口）

    /// 安全地调一个无参方法：对象不响应就返回 nil，不抛异常（C1）。
    /// NSObject.perform 遇到对象不响应的方法会抛 NSInvalidArgumentException
    ///（unrecognized selector），Swift 侧无 @try 兜底，直接 SIGABRT。
    /// 私有接口的 selector 苹果随时可能改名/删掉，必须先 responds(to:) 判断。
    private static func dx5SafePerform(_ target: AnyObject, _ selector: Selector) -> Unmanaged<AnyObject>? {
        // target 是 AnyObject 而不是 NSObjectProtocol：defaultWorkspace 是类方法，
        // 调用它要传类对象（NSObject.Type），而类对象不满足 NSObjectProtocol；
        // AnyObject 既能接实例也能接类对象，运行时按 Objective-C 动态派发。
        guard target.responds(to: selector) else { return nil }
        return target.perform(selector)
    }

    /// MobileCoreServices 框架句柄，只解析一次（H15）：原先每次刷新都 dlopen
    /// 且永不 dlclose，引用计数只增不减；static let 初始化是惰性的且线程安全。
    /// 先试私有框架路径，打不开再试公开框架路径（同名框架也可能在那里）。
    private static let dx5MobileCoreServicesHandle: UnsafeMutableRawPointer? = {
        for path in [
            "/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices"
        ] {
            if let handle = path.withCString({ dlopen($0, RTLD_NOW) }) {
                return handle
            }
        }
        return nil
    }()

    /// objc_getClass 函数指针，只解析一次（H15），初始化线程安全。
    /// 在 libobjc 里，RTLD_DEFAULT 能找到；RTLD_DEFAULT 是 C 宏 ((void *) -2)，
    /// Swift 导不进来（"structure not supported"），用等价的裸指针代替：
    /// bitPattern -2 就是 RTLD_DEFAULT 的值。句柄永不 dlclose，
    /// dlsym 到的类指针在库常驻的前提下一直有效。
    private static let dx5ObjcGetClassPointer: dx5ObjcGetClassFunction? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_getClass") else { return nil }
        return unsafeBitCast(sym, to: dx5ObjcGetClassFunction.self)
    }()

    /// 经 dlopen + dlsym(objc_getClass) 拿 LSApplicationWorkspace，
    /// 调 defaultWorkspace 再调 allApplications（不行再试 allInstalledApplications）。
    /// 沙盒 App 大概率拿不到（类拿不到 / 返回 nil / 空数组），此时返回 nil，走下一条路。
    /// 任何一步失败都返回 nil，不抛异常、不崩溃。
    private static func dx5AppsFromLSApplicationWorkspace() -> [dx5InstalledApp]? {
        guard dx5MobileCoreServicesHandle != nil else { return nil }
        guard let objcGetClass = dx5ObjcGetClassPointer else { return nil }
        guard let workspaceClass = "LSApplicationWorkspace".withCString({ objcGetClass($0) }) as? NSObject.Type else {
            return nil
        }

        // defaultWorkspace 是类方法，返回单例 workspace 对象。
        // 先 responds(to:) 判断（C1），不响应就返回 nil，不直接 perform。
        guard let workspace = dx5SafePerform(workspaceClass, NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject else {
            return nil
        }

        // 先试 allApplications，再试 allInstalledApplications，拿到非空数组为止。
        var rawApps: [AnyObject]?
        for selectorName in ["allApplications", "allInstalledApplications"] {
            if let value = dx5SafePerform(workspace, NSSelectorFromString(selectorName))?.takeUnretainedValue() as? [AnyObject],
               !value.isEmpty {
                rawApps = value
                break
            }
        }
        guard let rawApps else { return nil }

        var apps: [dx5InstalledApp] = []
        for raw in rawApps {
            guard let proxy = raw as? NSObject else { continue }
            // bundleIdentifier 是去重键，拿不到就跳过这一条（不编假 ID）。
            guard let bundleID = dx5SafePerform(proxy, NSSelectorFromString("bundleIdentifier"))?.takeUnretainedValue() as? String,
                  !bundleID.isEmpty else {
                continue
            }
            let name = dx5SafePerform(proxy, NSSelectorFromString("localizedName"))?.takeUnretainedValue() as? String
            // bundleURL 优先，拿不到再试 applicationBundleURL；两个都没有时大小为 nil。
            var bundleURL = dx5SafePerform(proxy, NSSelectorFromString("bundleURL"))?.takeUnretainedValue() as? URL
            if bundleURL == nil {
                bundleURL = dx5SafePerform(proxy, NSSelectorFromString("applicationBundleURL"))?.takeUnretainedValue() as? URL
            }
            let sizeInfo = bundleURL.map { dx5AppSize(at: $0) }
            apps.append(dx5InstalledApp(
                name: (name?.isEmpty == false) ? name : nil,
                bundleID: bundleID,
                bundleURL: bundleURL,
                size: sizeInfo?.size,
                sizeIsApproximate: sizeInfo?.approximate ?? false
            ))
        }
        return apps.isEmpty ? nil : apps
    }

    // MARK: - 第二条路：目录枚举（越狱环境）

    /// 枚举 /Applications（系统 App）与
    /// /var/containers/Bundle/Application（用户 App，每个子目录下的 .app）。
    /// 两个目录都读不到或都为空时返回 nil，走第三条路。
    private static func dx5AppsFromDirectories() -> [dx5InstalledApp]? {
        var apps: [dx5InstalledApp] = []
        apps += dx5AppsInApplicationsDirectory()
        apps += dx5AppsInUserContainersDirectory()
        return apps.isEmpty ? nil : apps
    }

    /// /Applications：每个 .app 目录读 Info.plist。
    private static func dx5AppsInApplicationsDirectory() -> [dx5InstalledApp] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: "/Applications") else { return [] }
        var apps: [dx5InstalledApp] = []
        for name in names where name.hasSuffix(".app") {
            let appURL = URL(fileURLWithPath: "/Applications").appendingPathComponent(name)
            if let app = dx5AppFromBundleDirectory(appURL) {
                apps.append(app)
            }
        }
        return apps
    }

    /// /var/containers/Bundle/Application：每个 UUID 子目录里找 .app。
    private static func dx5AppsInUserContainersDirectory() -> [dx5InstalledApp] {
        let fm = FileManager.default
        let containersPath = "/var/containers/Bundle/Application"
        guard let containerNames = try? fm.contentsOfDirectory(atPath: containersPath) else { return [] }
        var apps: [dx5InstalledApp] = []
        for containerName in containerNames {
            let containerURL = URL(fileURLWithPath: containersPath).appendingPathComponent(containerName)
            guard let names = try? fm.contentsOfDirectory(atPath: containerURL.path) else { continue }
            for name in names where name.hasSuffix(".app") {
                let appURL = containerURL.appendingPathComponent(name)
                if let app = dx5AppFromBundleDirectory(appURL) {
                    apps.append(app)
                }
            }
        }
        return apps
    }

    /// 从一个 .app 目录读 Info.plist，取显示名与 Bundle ID。
    /// Info.plist 读不到或没有 CFBundleIdentifier 时返回 nil（跳过该 App，不编假数据）。
    private static func dx5AppFromBundleDirectory(_ appURL: URL) -> dx5InstalledApp? {
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty else {
            return nil
        }
        // 显示名：CFBundleDisplayName 优先，CFBundleName 次之，都没有为 nil（展示时用 Bundle ID 代替）。
        var name = plist["CFBundleDisplayName"] as? String
        if name?.isEmpty != false {
            name = plist["CFBundleName"] as? String
        }
        if name?.isEmpty == true {
            name = nil
        }
        let sizeInfo = dx5AppSize(at: appURL)
        return dx5InstalledApp(
            name: name,
            bundleID: bundleID,
            bundleURL: appURL,
            size: sizeInfo.size,
            sizeIsApproximate: sizeInfo.approximate
        )
    }

    // MARK: - App 大小

    /// 用 FileManager 枚举 bundle 目录，累加文件大小。
    /// 枚举失败（目录打不开 / 中途出错）返回 size nil，该 App 大小记“未获得数据”，不拖垮整个列表。
    /// 跳过符号链接指向的外部路径（不跟随、不计大小、不下钻），防循环。
    /// 单个 App 最多枚举 10,000 个文件（H4）：越狱环境下几百个 App × 每个几千文件
    /// 全量枚举会拖几秒到几十秒；目录不计入上限（只计文件，H14），
    /// 超限不再返回 nil，改用已累加的部分和并标注 approximate（显示时加“约”），
    /// 排序时不再按 -1 把大 App 踢出前 20（H14）。
    private static func dx5AppSize(at bundleURL: URL) -> (size: Int64?, approximate: Bool) {
        let fm = FileManager.default
        var failed = false
        guard let enumerator = fm.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in
                failed = true
                return false
            }
        ) else {
            return (nil, false)
        }
        var total: Int64 = 0
        var fileCount = 0
        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isDirectoryKey]) else {
                continue
            }
            // 符号链接一律跳过：不计大小；指向目录的也不下钻，防循环。
            if values.isSymbolicLink == true {
                if values.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            // 目录本身不计大小、也不计入 10,000 上限（H14）。
            if values.isDirectory == true {
                continue
            }
            fileCount += 1
            if fileCount > 10_000 {
                return (total, true)
            }
            if let fileSize = values.fileSize {
                // 溢出保护：加不上就按已累加的部分和处理（标注“约”），不返回 nil。
                let size = Int64(fileSize)
                if size > 0, total > Int64.max - size {
                    return (total, true)
                }
                total += size
            }
        }
        return failed ? (nil, false) : (total, false)
    }

    // MARK: - 列表处理：去重、排序、截断、成组

    /// 去重（按 Bundle ID，保留第一次出现的）→ 按大小从大到小排序（大小未知排最后）
    /// → 取前 20 个；第一项是“共安装 X 个 App”（X 为去重后总数）。
    private static func dx5BuildInstalledAppsSection(from apps: [dx5InstalledApp]) -> InfoSection {
        // 去重：按 Bundle ID，保留第一次出现的。
        var seen = Set<String>()
        var unique: [dx5InstalledApp] = []
        for app in apps where seen.insert(app.bundleID).inserted {
            unique.append(app)
        }
        // 排序：大小从大到小；大小未知（nil）按 -1 算，排最后。
        // H14：超限的 App 现在是部分和（非 nil），不再被按 -1 踢出前 20。
        let sorted = unique.sorted { ($0.size ?? -1) > ($1.size ?? -1) }
        let top = Array(sorted.prefix(20))

        var items: [InfoItem] = [InfoItem(label: "共安装", value: "\(unique.count) 个 App")]
        for app in top {
            // label 是“App 名（Bundle ID）”，App 名拿不到就用 Bundle ID 代替。
            // 大小是部分和时显示加“约”（H14），如“约 2.3 GB”。
            let displayName = app.name ?? app.bundleID
            items.append(InfoItem(
                label: "\(displayName)（\(app.bundleID)）",
                value: dx5FormatAppSize(app.size, approximate: app.sizeIsApproximate)
            ))
        }
        return InfoSection(title: "已安装 App", items: items)
    }

    /// 大小格式化：≥1 GB 显示“X.X GB”，≥1 MB 显示“X.X MB”（一位小数），
    /// <1 MB 显示整数 KB（H17，如“50 KB”）；算不出显示“未获得数据”。
    /// 大小是部分和时前面加“约”（H14，如“约 2.3 GB”）。
    /// 换算用十进制（1 GB = 1,000,000,000 字节，1 MB = 1,000,000 字节），与本工程存储分组一致。
    private static func dx5FormatAppSize(_ bytes: Int64?, approximate: Bool = false) -> String {
        guard let bytes else { return "未获得数据" }
        let prefix = approximate ? "约 " : ""
        if bytes >= 1_000_000_000 {
            return prefix + String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
        }
        if bytes >= 1_000_000 {
            return prefix + String(format: "%.1f MB", Double(bytes) / 1_000_000.0)
        }
        return prefix + "\(bytes / 1_000) KB"
    }
}
