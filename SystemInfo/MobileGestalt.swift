import Foundation
import CryptoKit
import Darwin
import UIKit

// MARK: - 说明
//
// MobileGestalt 读写（做法参考 Kianuni/Erosion-CN，只学做法和键列表，
// 用自己的代码实现，没有拷它的文件）：
//   读：两条路——① MGCopyAnswer 实时查询（dlopen libMobileGestalt.dylib，
//      只读，不需要沙盒逃逸，侧载也能用）；② 直接读系统缓存 plist 文件。
//   写：整份 plist 读进内存 → 改 CacheExtra → 写前校验 → 原位写回
//      （pwrite 从 0 偏移写、绝不先截断成 0 字节、只在新数据更短时裁尾、
//       F_FULLFSYNC 落盘、读回逐字节校验、失败自动回滚原字节）。
//   安全：首次写前把原厂文件备份到 Documents/OriginalGestalt.plist，
//      附 SHA-256 摘要；危险键有写保护黑名单；恢复原厂备份时交叉核对
//      系统版本、CacheUUID、CacheData 长度、机型，不一致就拒绝写入。
//   不支持：CacheData 二进制槽位（如 green-tea / wapi / 混音等）。
//      那些键不在 CacheExtra 里，Erosion 是靠运行时从 libMobileGestalt.dylib
//      动态解析槽位偏移再改单个字节，需要按系统版本解析库布局，
//      本 App 不做这部分；写那些键会被黑名单拦截。
//   沙盒：写系统缓存文件需要 App 有文件系统访问权限（越狱或 TrollStore
//      安装）。普通侧载时文件不可写，写功能会如实报告“无权限”，
//      MGCopyAnswer 只读查询仍可用。本 App 不内置 worse_query 这类
//      沙盒逃逸（Erosion 靠它 + App Group  entitlement 拿权限，
//      且只支持到 iOS 27.3 beta 1），那是另外一块工作。

// MARK: - 路径

enum MGPath {
    /// 系统 MobileGestalt 缓存文件（Erosion 同款路径）
    static let systemPlistURL = URL(fileURLWithPath: "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist")
    /// 原厂备份（App Documents 内，备份文件不进 iCloud / Finder 迁移）
    static let backupURL = URL.documentsDirectory.appendingPathComponent("OriginalGestalt.plist")
    static let backupSHA256URL = URL.documentsDirectory.appendingPathComponent("OriginalGestalt.sha256")
    /// 写前快照（最近一次写入前的系统文件原样）
    static let preApplyURL = URL.documentsDirectory.appendingPathComponent("PreApplyGestalt.plist")
}

// MARK: - 值类型

enum MGValueKind: String, Codable {
    case bool
    case string
}

// MARK: - 键条目

/// 一个 MobileGestalt 键。key 是系统内部的混淆键名（Erosion 的 MGKey 同款字符串，
/// 这是调用 MobileGestalt 必须用的键名本身，不是抄的代码）。
struct MGItem: Identifiable, Codable, Hashable {
    let key: String
    let displayName: String
    let category: String
    let kind: MGValueKind
    /// 只读：只查不改（设备信息类、或写入会触发缓存重置的键）
    let readOnly: Bool
    /// 额外风险提示，改之前显示给用户
    let warning: String?

    var id: String { key }

    init(key: String, displayName: String, category: String, kind: MGValueKind, readOnly: Bool = false, warning: String? = nil) {
        self.key = key
        self.displayName = displayName
        self.category = category
        self.kind = kind
        self.readOnly = readOnly
        self.warning = warning
    }
}

// MARK: - 内置键表（从 Erosion 的 MGKey 键列表里挑的常用、安全键）

enum MGKeyCatalog {
    static let categories = ["地区", "Apple 智能", "硬件功能", "内部", "设备信息"]

    static let builtIn: [MGItem] = [
        // MARK: 地区（字符串键，可改）
        MGItem(key: "h63QSdBCiT/z0WU6rdQv6Q", displayName: "地区代码 (RegionCode)", category: "地区", kind: .string,
               warning: "改地区代码后，Apple 智能、快门音等区域特性会跟着变；改完需重启手机生效。"),
        MGItem(key: "yK+xavymRGZ3xWc1tb8XDg", displayName: "系统销售地区 (RegionInfoFromSysconfig)", category: "地区", kind: .string),
        MGItem(key: "97JDvERpVwO+GHtthIh7hA", displayName: "监管型号 (RegulatoryModelNumber)", category: "地区", kind: .string,
               warning: "监管型号（Axxxx）要和机型对应，填错可能导致型号显示异常；不清楚就不要改。"),
        MGItem(key: "zHeENZu+wbg7PUprwNwBWg", displayName: "销售地区 (RegionInfo)", category: "地区", kind: .string, readOnly: true,
               warning: "iOS 27 上这个键不是缓存键，写入会触发开机缓存重置，所以只读不改。"),
        // MARK: Apple 智能（布尔键，可改）
        MGItem(key: "A62OafQ85EJAiiqKn4agtg", displayName: "Apple 智能总开关", category: "Apple 智能", kind: .bool,
               warning: "给不支持 Apple 智能的旧机型开总开关后，还需下载端侧 AI 模型才能真正用上。"),
        MGItem(key: "XNCjqOupLM/S8fNyxRNQTA", displayName: "相册“消除”功能", category: "Apple 智能", kind: .bool),
        MGItem(key: "YgYIIViDt1kgzyIsIV61vA", displayName: "备忘录手写体合成", category: "Apple 智能", kind: .bool),
        // MARK: 硬件功能（布尔键，可改）
        MGItem(key: "YlEtTtHlNesRBMal1CqRaA", displayName: "灵动岛特性", category: "硬件功能", kind: .bool),
        MGItem(key: "2OOJf1VhaM7NxfRok3HbWQ", displayName: "全天候显示 (AOD)", category: "硬件功能", kind: .bool,
               warning: "非 LTPO 屏幕的机型开 AOD 会增加待机耗电。"),
        MGItem(key: "j8/Omm6s1lsmTDFsXjsBfA", displayName: "全天候显示时间", category: "硬件功能", kind: .bool),
        MGItem(key: "ykpu7qyhqFweVMKtxNylWA", displayName: "AOD 鲜艳度", category: "硬件功能", kind: .bool),
        MGItem(key: "37NVydb//GP/GrhuTN+exg", displayName: "80% 充电上限", category: "硬件功能", kind: .bool),
        MGItem(key: "QHxt+hGLaBPbQJbXiUJX3w", displayName: "开关机提示音", category: "硬件功能", kind: .bool),
        MGItem(key: "yZf3GTRMGTuwSV/lD7Cagw", displayName: "轻点唤醒", category: "硬件功能", kind: .bool),
        MGItem(key: "CwvKxM2cEogD3p+HYgaW0Q", displayName: "相机控制按键", category: "硬件功能", kind: .bool),
        MGItem(key: "cT44WE1EohiwRzhsZ8xEsw", displayName: "操作按钮", category: "硬件功能", kind: .bool),
        MGItem(key: "HCzWusHQwZDea6nNhaKndw", displayName: "车祸检测", category: "硬件功能", kind: .bool),
        MGItem(key: "yhHcB0iH0d1XzPO/CFd3ow", displayName: "Apple Pencil 支持", category: "硬件功能", kind: .bool),
        MGItem(key: "6IejgN+1Fmu5/QrZFOIeNw", displayName: "PWM 调光", category: "硬件功能", kind: .bool),
        MGItem(key: "SAGvsp6O6kAQ4fEfDJpC4Q", displayName: "液态玻璃低功耗渲染", category: "硬件功能", kind: .bool),
        // MARK: 内部（布尔键，可改，有风险）
        MGItem(key: "EqrsVvjcYDdxHBiQmGhAWw", displayName: "Apple 内部安装模式", category: "内部", kind: .bool,
               warning: "开启后可能影响部分正常功能（如无法从 App Store 重新安装自带系统应用），且与 Apple 智能互斥。"),
        MGItem(key: "LBJfwOEzExRxzlAnSuI7eg", displayName: "内部版本标识", category: "内部", kind: .bool,
               warning: "主要用于在“设置”里显示内部存储调试信息，部分设备上可能引发兼容问题。"),
        // MARK: 设备信息（字符串键，只读）
        MGItem(key: "+3Uf0Pm5F8Xy7Onyvko0vA", displayName: "设备类型 (DeviceClass)", category: "设备信息", kind: .string, readOnly: true),
        MGItem(key: "h9jDsbgj7xIVeIQ8S3/X3Q", displayName: "机型标识符 (ProductType)", category: "设备信息", kind: .string, readOnly: true),
        MGItem(key: "Z/dqyWS6OZTRy10UcmUAhw", displayName: "设备产品名称", category: "设备信息", kind: .string, readOnly: true),
        MGItem(key: "bbtR9jQx50Fv5Af/affNtA", displayName: "设备市场名称", category: "设备信息", kind: .string, readOnly: true),
    ]

    /// 写保护黑名单：这些键禁止写入 CacheExtra（Erosion 的 mgIsDangerousCacheExtraKey 同款思路）。
    /// 返回拦截原因，nil 表示不在黑名单里。
    static func blockedReason(forKey key: String) -> String? {
        let blocked: [String: String] = [
            "zHeENZu+wbg7PUprwNwBWg": "RegionInfo（iOS 27 非缓存键，注入将触发开机缓存重置）",
            "0L5PkT61qoH1b/B1USWqjQ": "RegionalBehaviorChinaBrick（非缓存硬件键，注入将触发开机重置）",
            "gD8SNRcHQeIxCAvsp+2vjA": "WSKU（无线电射频校准数据，篡改可致 Wi-Fi / 蓝牙瘫痪）",
            "sFTm4FEVKVfdZ0ChdwQY1g": "WifiAntennaSKUVersion（天线校准参数，禁止篡改）",
            "91LyMcx4z1w3SGVeqteMnA": "BasebandRegionSKU（基带射频参数，篡改可致基带死锁）",
            "iyfxmLogGVIaH7aEgqwcIA": "green-tea（属于 CacheData 二进制槽位，禁止注入 CacheExtra）",
            "4snMZS8LJkSctKypt2m+xA": "not-green-tea（属于 CacheData 二进制槽位，禁止注入 CacheExtra）",
            "hiHut/WR+B9Lx/vd0WyeNg": "wapi（属于 CacheData 二进制槽位，禁止注入 CacheExtra）",
            "green-tea": "green-tea（明文冲突键，禁止注入 CacheExtra）",
            "not-green-tea": "not-green-tea（明文冲突键，禁止注入 CacheExtra）",
            "wapi": "wapi（明文冲突键，禁止注入 CacheExtra）",
            "aVL5GE3tx0LSCI/ErfrJGA": "混音 Audio Mix（属于 CacheData 二进制槽位，本 App 不支持改槽位）",
            "X6NGcYcvHmbqlR8hLXASJA": "空间音频录制（属于 CacheData 二进制槽位，本 App 不支持改槽位）",
            "/EVOCjM/Nmb2roP5ebtEFA": "FaceTime 空间音频（属于 CacheData 二进制槽位，本 App 不支持改槽位）",
            "gQDt76Te0SPw7N8oTLrBFw": "按下快门瞬间抓拍（属于 CacheData 二进制槽位，本 App 不支持改槽位）",
            "4fh9efw4o1yaFqkXNCXoeA": "高血压趋势评估（属于 CacheData 二进制槽位，本 App 不支持改槽位）",
            "CacheData": "顶层系统保留字段",
            "CacheUUID": "顶层系统保留字段",
            "CacheVersion": "顶层系统保留字段",
        ]
        return blocked[key]
    }
}

// MARK: - 访问状态

/// MobileGestalt 的访问状态（每次进页面时实测，不是写死的）
enum MGAccess: String {
    /// 还没检测
    case unknown = "未检测"
    /// 只能用 MGCopyAnswer 实时查询，系统缓存文件读不到（普通侧载的常见状态）
    case liveOnly = "仅实时查询可用"
    /// 缓存文件可读、不可写（能看文件里的值，改不了）
    case fileReadOnly = "文件可读、不可写"
    /// 缓存文件可读可写（越狱 / TrollStore 安装，写功能可用）
    case readWrite = "可读可写"
}

// MARK: - 工具函数（纯函数，方便测试与复用）

/// 把任意 plist 值格式化成一行可读文本
func mgFormatValue(_ val: Any?) -> String {
    guard let val else { return "（不存在 / 已移除）" }
    if let num = val as? NSNumber {
        if CFGetTypeID(num) == CFBooleanGetTypeID() {
            return num.boolValue ? "true (Bool)" : "false (Bool)"
        }
        if CFNumberIsFloatType(num) {
            return "\(num.doubleValue) (Float)"
        }
        return num.stringValue
    }
    if let str = val as? String { return str.isEmpty ? "\"\"" : str }
    if let data = val as? Data { return "<Data: \(data.count) 字节>" }
    if let arr = val as? NSArray { return "<Array: \(arr.count) 项>" }
    if let dict = val as? NSDictionary { return "<Dict: \(dict.count) 项>" }
    return String(describing: val)
}

/// Data 的 SHA-256 十六进制摘要
func mgSHA256Hex(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
}

/// 把文件排除在 iCloud / Finder 设备迁移备份之外
func mgExcludeFromBackup(_ url: URL) {
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? target.setResourceValues(values)
}

/// 写前校验：待写入的数据必须是合法的 MobileGestalt plist
///（够大、是字典、有非空 CacheExtra、有非空 CacheData）
func mgValidatePlistData(_ data: Data) -> (Bool, String) {
    guard data.count > 256 else {
        return (false, "待写入的 MobileGestalt 数据过小（\(data.count) 字节），已拦截写入。")
    }
    guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let dict = obj as? NSDictionary else {
        return (false, "待写入的数据不是合法的 Plist 字典，已拦截写入。")
    }
    guard let cacheExtra = dict["CacheExtra"] as? NSDictionary, cacheExtra.count > 0 else {
        return (false, "待写入的 Plist 缺少有效的 CacheExtra 字典，已拦截写入。")
    }
    guard let cacheData = dict["CacheData"] as? Data, !cacheData.isEmpty else {
        return (false, "待写入的 Plist 缺少有效的 CacheData 二进制段，已拦截写入。")
    }
    return (true, "ok")
}

/// 机型标识（sysctl hw.machine），用于恢复备份时核对机型
func mgMachineIdentifier() -> String {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    guard size > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.machine", &buffer, &size, nil, 0) == 0 else { return "" }
    return String(cString: buffer)
}

/// CacheVersion 转字符串（H14）：这个值在不同 iOS 版本里可能是字符串，也可能是数字（NSNumber）。
/// 原先调用方只认 String（`as? String ?? ""`），数字时读成 ""，跨版本核对直接跳过——
/// 备份来自另一个 iOS 版本也拦不住。
func mgCacheVersionString(_ value: Any?) -> String {
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return ""
}

// MARK: - 原位安全写（pwrite + F_FULLFSYNC + 读回校验 + 失败回滚）
//
// 做法参考 Erosion 的 writeFileAtomically：绝不先把文件截断成 0 字节，
// 直接从偏移 0 用 pwrite 覆盖；新数据更短时才裁尾；F_FULLFSYNC 落盘；
// 读回逐字节比对；任何一步失败都把原字节写回去。

private enum MGWriteError: LocalizedError {
    case open(errno: Int32)
    case truncate(errno: Int32)
    case write(errno: Int32)
    case sync(errno: Int32)
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .open(let e): return "打开文件描述符失败 (errno=\(e))"
        case .truncate(let e): return "裁剪文件尾部失败 (errno=\(e))"
        case .write(let e): return "写入文件块失败 (errno=\(e))"
        case .sync(let e): return "物理闪存同步 F_FULLFSYNC 失败 (errno=\(e))"
        case .verificationFailed: return "写后描述符字节比对不一致"
        }
    }
}

private func mgFullFsyncSafe(_ fd: Int32) -> Bool {
    if fcntl(fd, F_FULLFSYNC) == 0 { return true }
    return fsync(fd) == 0
}

private func mgPwriteAll(_ fd: Int32, _ data: Data, startOffset: off_t) throws {
    guard !data.isEmpty else { return }
    try data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else {
            throw MGWriteError.write(errno: EFAULT)
        }
        var written = 0
        while written < data.count {
            let res = pwrite(fd, base.advanced(by: written), data.count - written, startOffset + off_t(written))
            if res > 0 {
                written += res
                continue
            }
            if res < 0 && errno == EINTR { continue }
            throw MGWriteError.write(errno: errno)
        }
    }
}

private func mgReadAll(_ fd: Int32) throws -> Data {
    var res = Data()
    var buf = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buf.withUnsafeMutableBytes { rawBuffer in
            read(fd, rawBuffer.baseAddress, rawBuffer.count)
        }
        if count > 0 {
            res.append(buf, count: count)
            continue
        }
        if count == 0 { return res }
        if errno == EINTR { continue }
        throw MGWriteError.verificationFailed
    }
}

/// 原位写文件：保留 inode、属主、权限；失败自动回滚原字节。
/// 返回 (成功, 说明)。
func mgWriteFileAtomically(_ data: Data, to url: URL) -> (Bool, String) {
    if data.isEmpty {
        return (false, "安全拦截：禁止向目标文件原位写入 0 字节空数据！")
    }
    guard let original = try? Data(contentsOf: url) else {
        return (false, "无法读取原文件备份数据，已中止原位写入！")
    }
    let fd = url.path.withCString { open($0, O_RDWR | O_CLOEXEC | O_NOFOLLOW) }
    guard fd >= 0 else {
        return (false, "打开文件描述符失败 (errno=\(errno))")
    }
    defer { close(fd) }

    do {
        // 1. 直接从偏移 0 用 pwrite 覆盖（绝不先 ftruncate 到 0）
        try mgPwriteAll(fd, data, startOffset: 0)
        // 2. 新数据更短时才裁掉尾部
        if data.count < original.count {
            guard ftruncate(fd, off_t(data.count)) == 0 else {
                throw MGWriteError.truncate(errno: errno)
            }
        }
        // 3. 刷到物理闪存
        guard mgFullFsyncSafe(fd) else {
            throw MGWriteError.sync(errno: errno)
        }
        // 4. 读回逐字节校验
        guard lseek(fd, 0, SEEK_SET) == 0 else {
            throw MGWriteError.verificationFailed
        }
        let verify = try mgReadAll(fd)
        guard verify == data else {
            throw MGWriteError.verificationFailed
        }
    } catch {
        // 失败：把原字节写回去
        if (try? mgPwriteAll(fd, original, startOffset: 0)) != nil {
            _ = ftruncate(fd, off_t(original.count))
            _ = mgFullFsyncSafe(fd)
        }
        return (false, "原位写入或物理落盘校验失败，已执行原位回滚：\(error.localizedDescription)")
    }
    return (true, "succeeded")
}

// MARK: - MGCopyAnswer 实时查询（只读）
//
// 从 /usr/lib/libMobileGestalt.dylib 里动态解析 MGCopyAnswer，
// 遵循 CoreFoundation 的 +1 Copy 规则（takeRetainedValue 交给 ARC）。
// 这条路不需要沙盒逃逸，普通侧载也能用；只能读，不能写。

private typealias MGCopyAnswerFn = @convention(c) (CFString) -> Unmanaged<CFTypeRef>?

private let mgCopyAnswerFn: MGCopyAnswerFn? = {
    let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY | RTLD_LOCAL)
    guard let sym = dlsym(handle ?? UnsafeMutableRawPointer(bitPattern: -2), "MGCopyAnswer") else {
        return nil
    }
    return unsafeBitCast(sym, to: MGCopyAnswerFn.self)
}()

/// 实时查询一个键的当前值（系统实际返回的值）。查不到返回 nil。
func mgQueryLiveRaw(forKey key: String) -> Any? {
    #if os(iOS) && !targetEnvironment(simulator)
    guard let fn = mgCopyAnswerFn, !key.isEmpty else { return nil }
    return fn(key as CFString)?.takeRetainedValue()
    #else
    return nil
    #endif
}

// MARK: - Store

/// MobileGestalt 的读写状态机。文件操作都在后台线程做，界面状态在主线程发布。
@MainActor
final class MobileGestaltStore: ObservableObject {
    @Published var access: MGAccess = .unknown
    /// 访问状态的补充说明（比如为什么不可写）
    @Published var accessDetail: String = ""
    /// 原厂备份是否存在且校验通过
    @Published var backupExists = false
    /// 原厂备份文件是否存在（结构合法，不论 SHA 校验是否通过）。
    /// 与 backupExists 的区别：backupExists 要求 SHA-256 也通过；
    /// 老备份没有 SHA 文件时 backupExists 为 false，但 backupFileExists 为 true，
    /// 恢复仍可用（F6：界面区分“已有（未校验）”和“已有（校验通过）”）。
    @Published var backupFileExists = false
    /// 内存里的系统缓存字典（从文件读到的）
    @Published var liveDict = NSMutableDictionary()
    /// 内存里的原厂备份字典
    @Published var backupDict = NSMutableDictionary()
    @Published var isBusy = false
    /// 重建系统纯净缓存后、重启之前是否禁止写入（H13）。
    /// 重建会删掉备份和系统缓存文件；重启前系统还没从硬件重新生成原厂参数，
    /// 这时再改键，setValue 会把已被改过的文件存为新的“原厂备份”，基准被污染。
    /// 重启后 App 重新创建 Store，这个内存标记自动清零，写功能恢复。
    private var cleanRebuildPending = false

    /// 自定义键（存在 UserDefaults 里）
    @Published var customKeys: [MGItem] = [] {
        didSet { saveCustomKeys() }
    }

    private static let customKeysDefaultsKey = "mgCustomKeys"

    var cacheExtra: NSMutableDictionary {
        liveDict["CacheExtra"] as? NSMutableDictionary ?? NSMutableDictionary()
    }

    var backupExtra: NSDictionary {
        backupDict["CacheExtra"] as? NSDictionary ?? NSDictionary()
    }

    /// 全部键：内置 + 自定义
    var allItems: [MGItem] {
        MGKeyCatalog.builtIn + customKeys
    }

    init() {
        loadCustomKeys()
    }

    // MARK: - 自定义键持久化

    private func loadCustomKeys() {
        guard let data = UserDefaults.standard.data(forKey: Self.customKeysDefaultsKey),
              let items = try? JSONDecoder().decode([MGItem].self, from: data) else {
            customKeys = []
            return
        }
        customKeys = items
    }

    private func saveCustomKeys() {
        guard let data = try? JSONEncoder().encode(customKeys) else { return }
        UserDefaults.standard.set(data, forKey: Self.customKeysDefaultsKey)
    }

    func addCustomKey(_ item: MGItem) {
        guard !allItems.contains(where: { $0.key == item.key }) else { return }
        customKeys.append(item)
    }

    func removeCustomKey(_ item: MGItem) {
        customKeys.removeAll { $0.key == item.key }
    }

    // MARK: - 检测与加载

    /// 检测访问状态并加载文件 + 备份（进页面时调一次）。
    /// 读不到系统文件也不崩，只是访问状态变成“仅实时查询可用”。
    func refresh() async {
        let result = await Task.detached(priority: .userInitiated) { () -> (MGAccess, String, NSMutableDictionary, NSMutableDictionary, Bool, Bool) in
            let fm = FileManager.default
            let sysPath = MGPath.systemPlistURL.path
            let readable = fm.isReadableFile(atPath: sysPath)
            let writable = fm.isWritableFile(atPath: sysPath)

            var dict = NSMutableDictionary()
            if readable,
               let data = try? Data(contentsOf: MGPath.systemPlistURL),
               let obj = try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary {
                dict = obj
            }

            var backup = NSMutableDictionary()
            var backupFileOK = false
            var backupOK = false
            if let data = try? Data(contentsOf: MGPath.backupURL),
               mgValidatePlistData(data).0,
               let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? NSDictionary {
                backup = NSMutableDictionary(dictionary: obj)
                backupFileOK = true
                // F6：SHA 文件缺失或格式不对时，校验不通过（原先直接算通过，
                // 界面显示“已有（校验通过）”，实际上根本没校验）。
                // 备份文件本身仍在（backupFileOK），界面显示“已有（未校验）”。
                if let savedHexData = try? Data(contentsOf: MGPath.backupSHA256URL),
                   let savedHex = String(data: savedHexData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   savedHex.count == 64 {
                    backupOK = (mgSHA256Hex(data).caseInsensitiveCompare(savedHex) == .orderedSame)
                } else {
                    backupOK = false
                }
            }

            let access: MGAccess
            let detail: String
            if readable && writable {
                access = .readWrite
                detail = "系统缓存文件可读可写，修改功能可用。"
            } else if readable {
                access = .fileReadOnly
                detail = "系统缓存文件可读、不可写。修改需要越狱或 TrollStore 安装（带文件访问权限）；实时查询仍可用。"
            } else {
                access = .liveOnly
                detail = "读不到系统缓存文件（沙盒限制）。修改需要越狱或 TrollStore 安装；实时查询（MGCopyAnswer）仍可用。"
            }
            return (access, detail, dict, backup, backupFileOK, backupOK)
        }.value
        access = result.0
        accessDetail = result.1
        liveDict = result.2
        backupDict = result.3
        backupFileExists = result.4
        backupExists = result.5
    }

    // MARK: - 取值

    /// 实时值（MGCopyAnswer 系统实际返回的值）
    func liveValue(forKey key: String) -> Any? {
        mgQueryLiveRaw(forKey: key)
    }

    /// 缓存文件里的值
    func fileValue(forKey key: String) -> Any? {
        cacheExtra[key]
    }

    /// 原厂备份里的值
    func originalValue(forKey key: String) -> Any? {
        backupExtra[key]
    }

    /// 列表行显示的值：优先实时值，其次文件值，都没有显示“不存在”
    func displayValue(forKey key: String) -> String {
        if let live = liveValue(forKey: key) {
            return mgFormatValue(live)
        }
        if let file = fileValue(forKey: key) {
            return mgFormatValue(file)
        }
        return "（不存在 / 已移除）"
    }

    // MARK: - 写

    /// 改一个键的值。完整流程：黑名单检查 → 确保有原厂备份 →
    /// 内存里改 CacheExtra → 序列化校验 → 写前快照 → 原位写回 →
    /// 读回校验 → 重新加载。返回 (成功, 说明)。
    func setValue(_ value: Any, forKey key: String) async -> (Bool, String) {
        if let reason = MGKeyCatalog.blockedReason(forKey: key) {
            return (false, "已拦截危险键：\(reason)")
        }
        guard access == .readWrite else {
            return (false, "当前无法写入系统缓存文件。\(accessDetail)")
        }
        // H13：刚重建过纯净缓存、还没重启时禁止写入，否则会把改过的文件存为新的“原厂备份”。
        if cleanRebuildPending {
            return (false, "刚重建了系统纯净缓存，请先重启手机，等系统重新生成原厂参数后再修改。")
        }
        // H3：入口处判断 isBusy，串行化写操作。Store 在 @MainActor 上，查+置是原子的；
        // 原先只用 isBusy 禁 UI 按钮，两次写能在前一次的 Task.detached 完成前又发起，
        // 后一次可能读到前一次写一半的文件。
        if isBusy {
            return (false, "已有写入正在进行，请稍后再试。")
        }
        isBusy = true
        defer { isBusy = false }

        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            // 1. 确保有原厂备份（没有就先备份当前系统文件）
            if !FileManager.default.fileExists(atPath: MGPath.backupURL.path) {
                guard let liveData = try? Data(contentsOf: MGPath.systemPlistURL) else {
                    return (false, "备份原厂文件失败：读不到当前系统缓存文件。")
                }
                let check = mgValidatePlistData(liveData)
                guard check.0 else {
                    return (false, "备份原厂文件失败：\(check.1)")
                }
                do {
                    try liveData.write(to: MGPath.backupURL, options: .atomic)
                    mgExcludeFromBackup(MGPath.backupURL)
                    try Data(mgSHA256Hex(liveData).utf8).write(to: MGPath.backupSHA256URL, options: .atomic)
                    mgExcludeFromBackup(MGPath.backupSHA256URL)
                } catch {
                    return (false, "备份原厂文件失败：\(error.localizedDescription)")
                }
            }

            // 2. 读当前系统文件，在内存里改
            guard let liveData = try? Data(contentsOf: MGPath.systemPlistURL),
                  var dict = (try? PropertyListSerialization.propertyList(from: liveData, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary) else {
                return (false, "读当前系统缓存文件失败。")
            }
            guard let extra = dict["CacheExtra"] as? NSMutableDictionary else {
                return (false, "当前系统文件缺少 CacheExtra 字典，已中止写入。")
            }
            extra[key] = value

            // 3. 序列化 + 校验
            guard let newData = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) else {
                return (false, "序列化修改后的数据失败。")
            }
            let check = mgValidatePlistData(newData)
            guard check.0 else {
                return (false, "写前校验未通过：\(check.1)")
            }

            // 4. 写前快照
            try? liveData.write(to: MGPath.preApplyURL, options: .atomic)
            mgExcludeFromBackup(MGPath.preApplyURL)

            // 5. 原位写回（带读回校验与自动回滚）
            let writeRes = mgWriteFileAtomically(newData, to: MGPath.systemPlistURL)
            guard writeRes.0 else {
                return (false, "写入失败：\(writeRes.1)")
            }

            // 6. 重新读回验证
            guard let verifyData = try? Data(contentsOf: MGPath.systemPlistURL),
                  verifyData == newData else {
                return (false, "写后读回校验未通过，数据不一致。")
            }
            return (true, "已写入并通过读回校验。改完请重启手机生效。")
        }.value

        if result.0 {
            await refresh()
        }
        return result
    }

    /// 把一个键恢复成原厂备份里的值（备份里没有就删掉这个键）。
    /// F7：没有原厂备份时不允许恢复——原先不检查 backupExists，originalValue 为 nil
    /// 时会走 removeObject 把键删掉，按钮文案却是“恢复原值”，实际是删除。
    func restoreKey(_ key: String) async -> (Bool, String) {
        guard access == .readWrite else {
            return (false, "当前无法写入系统缓存文件。\(accessDetail)")
        }
        if let reason = MGKeyCatalog.blockedReason(forKey: key) {
            return (false, "已拦截危险键：\(reason)")
        }
        guard backupFileExists else {
            return (false, "没有原厂备份，无法恢复原值。")
        }
        // H13：刚重建过纯净缓存、还没重启时禁止写入（同 setValue）。
        if cleanRebuildPending {
            return (false, "刚重建了系统纯净缓存，请先重启手机，等系统重新生成原厂参数后再修改。")
        }
        // H3：入口处判断 isBusy，串行化写操作（同 setValue）。
        if isBusy {
            return (false, "已有写入正在进行，请稍后再试。")
        }
        isBusy = true
        defer { isBusy = false }

        let original = originalValue(forKey: key)
        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            guard let liveData = try? Data(contentsOf: MGPath.systemPlistURL),
                  var dict = (try? PropertyListSerialization.propertyList(from: liveData, options: [.mutableContainersAndLeaves], format: nil) as? NSMutableDictionary) else {
                return (false, "读当前系统缓存文件失败。")
            }
            guard let extra = dict["CacheExtra"] as? NSMutableDictionary else {
                return (false, "当前系统文件缺少 CacheExtra 字典，已中止写入。")
            }
            if let original {
                extra[key] = original
            } else {
                extra.removeObject(forKey: key)
            }
            guard let newData = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0),
                  mgValidatePlistData(newData).0 else {
                return (false, "写前校验未通过。")
            }
            try? liveData.write(to: MGPath.preApplyURL, options: .atomic)
            mgExcludeFromBackup(MGPath.preApplyURL)
            let writeRes = mgWriteFileAtomically(newData, to: MGPath.systemPlistURL)
            guard writeRes.0 else {
                return (false, "写入失败：\(writeRes.1)")
            }
            return (true, "已恢复原厂值。改完请重启手机生效。")
        }.value

        if result.0 {
            await refresh()
        }
        return result
    }

    /// 恢复全部原厂备份。交叉核对系统版本、CacheUUID、CacheData 长度、
    /// 机型四项，任何一项不一致就拒绝写入（防止跨版本、跨机型覆盖）。
    func restoreAllFromBackup() async -> (Bool, String) {
        guard access == .readWrite else {
            return (false, "当前无法写入系统缓存文件。\(accessDetail)")
        }
        // F6：备份门控用 backupFileExists（文件存在且结构合法），不是 backupExists。
        // 老备份没有 SHA 文件时 backupExists 为 false（未校验），但文件本身是好的，
        // 恢复仍应可用；SHA 文件存在但对不上的，才拒绝（备份可能被改过）。
        guard backupFileExists,
              let backupData = try? Data(contentsOf: MGPath.backupURL),
              mgValidatePlistData(backupData).0,
              let backupDict = try? PropertyListSerialization.propertyList(from: backupData, options: [], format: nil) as? NSDictionary else {
            return (false, "原厂备份缺失或校验未通过，无法恢复。可用下方的“重建系统纯净缓存”让系统在重启时重新生成原厂参数。")
        }
        // SHA 文件存在但对不上 → 备份可能被改过，拒绝恢复。
        if let savedHexData = try? Data(contentsOf: MGPath.backupSHA256URL),
           let savedHex = String(data: savedHexData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           savedHex.count == 64,
           mgSHA256Hex(backupData).caseInsensitiveCompare(savedHex) != .orderedSame {
            return (false, "原厂备份 SHA-256 校验未通过（备份可能被改过），已拒绝恢复。可用下方的“重建系统纯净缓存”让系统在重启时重新生成原厂参数。")
        }
        // H13：刚重建过纯净缓存、还没重启时禁止写入（同 setValue）。
        if cleanRebuildPending {
            return (false, "刚重建了系统纯净缓存，请先重启手机，等系统重新生成原厂参数后再修改。")
        }
        // H3：入口处判断 isBusy，串行化写操作（同 setValue）。
        if isBusy {
            return (false, "已有写入正在进行，请稍后再试。")
        }
        isBusy = true
        defer { isBusy = false }

        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            guard let liveData = try? Data(contentsOf: MGPath.systemPlistURL),
                  let liveDict = try? PropertyListSerialization.propertyList(from: liveData, options: [], format: nil) as? NSDictionary else {
                return (false, "读当前系统缓存文件失败。")
            }
            // H14：CacheVersion 可能是字符串，也可能是数字（NSNumber），两种都要认。
            // 原先只认 String，数字时读成 ""，跨版本核对直接跳过。
            let backupBuild = mgCacheVersionString(backupDict["CacheVersion"])
            let liveBuild = mgCacheVersionString(liveDict["CacheVersion"])
            if !backupBuild.isEmpty && !liveBuild.isEmpty && backupBuild != liveBuild {
                return (false, "已拦截跨 iOS 版本备份覆盖：备份来自 \(backupBuild)，当前系统是 \(liveBuild)。请用“重建系统纯净缓存”恢复。")
            }
            let backupUUID = backupDict["CacheUUID"] as? String ?? ""
            let liveUUID = liveDict["CacheUUID"] as? String ?? ""
            if !backupUUID.isEmpty && !liveUUID.isEmpty && backupUUID.caseInsensitiveCompare(liveUUID) != .orderedSame {
                return (false, "已拦截 CacheUUID 不匹配的还原。请用“重建系统纯净缓存”恢复。")
            }
            let backupLen = (backupDict["CacheData"] as? Data)?.count ?? 0
            let liveLen = (liveDict["CacheData"] as? Data)?.count ?? 0
            if backupLen > 0 && liveLen > 0 && backupLen != liveLen {
                return (false, "已拦截 CacheData 长度不一致的还原（备份 \(backupLen) 字节，当前 \(liveLen) 字节）。请用“重建系统纯净缓存”恢复。")
            }
            let backupExtra = backupDict["CacheExtra"] as? NSDictionary
            let backupProd = backupExtra?["h9jDsbgj7xIVeIQ8S3/X3Q"] as? String ?? ""
            let hardware = mgMachineIdentifier()
            if !backupProd.isEmpty && !hardware.isEmpty && backupProd != hardware {
                return (false, "已拦截跨机型备份还原：备份来自 \(backupProd)，本机是 \(hardware)。请用“重建系统纯净缓存”恢复。")
            }

            try? liveData.write(to: MGPath.preApplyURL, options: .atomic)
            mgExcludeFromBackup(MGPath.preApplyURL)
            let writeRes = mgWriteFileAtomically(backupData, to: MGPath.systemPlistURL)
            guard writeRes.0 else {
                return (false, "写入失败：\(writeRes.1)")
            }
            return (true, "已恢复原厂备份并通过读回校验。建议重启一次手机，确保所有底层参数彻底复原。")
        }.value

        if result.0 {
            await refresh()
        }
        return result
    }

    /// 重建系统纯净缓存：归档当前备份，删除系统缓存文件，
    /// 让 iOS 在重启时从硬件熔丝重新生成 100% 原厂参数。
    /// 这是备份损坏、跨版本、跨机型时的最后恢复手段。
    func rebuildCleanCache() async -> (Bool, String) {
        guard access == .readWrite else {
            return (false, "当前无法写入系统缓存文件。\(accessDetail)")
        }
        // H3：入口处判断 isBusy，串行化写操作（同 setValue）。
        if isBusy {
            return (false, "已有写入正在进行，请稍后再试。")
        }
        isBusy = true
        defer { isBusy = false }

        let result = await Task.detached(priority: .userInitiated) { () -> (Bool, String) in
            let fm = FileManager.default
            // 先把现有备份归档，别直接删
            if fm.fileExists(atPath: MGPath.backupURL.path) {
                let archiveURL = URL.documentsDirectory.appendingPathComponent("ArchivedOriginalGestalt_\(Int(Date().timeIntervalSince1970)).plist")
                try? fm.copyItem(at: MGPath.backupURL, to: archiveURL)
                mgExcludeFromBackup(archiveURL)
                try? fm.removeItem(at: MGPath.backupURL)
            }
            try? fm.removeItem(at: MGPath.backupSHA256URL)
            guard fm.fileExists(atPath: MGPath.systemPlistURL.path) else {
                return (false, "系统缓存文件已不存在，无需重建。")
            }
            do {
                try fm.removeItem(at: MGPath.systemPlistURL)
            } catch {
                return (false, "删除系统缓存文件失败：\(error.localizedDescription)")
            }
            return (true, "已删除当前 MobileGestalt 缓存。请立即重启手机，系统将在开机时从硬件熔丝重新生成 100% 原厂参数。")
        }.value

        if result.0 {
            // H13：重建后、重启前禁止写入——系统还没重新生成原厂参数，
            // 这时再改键会把改过的文件存为新的“原厂备份”。
            cleanRebuildPending = true
            await refresh()
        }
        return result
    }
}
