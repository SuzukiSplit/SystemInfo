import Foundation
import Darwin

// MARK: - DeviceInfo 扩展：内存细分与存储细分
//
// 只用 iOS 16 能用的公开 API。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、但能用 →“未获得数据”；
// “不可用”只留给真正没有这项能力/接口的情况（如没有公开 API）。
// 本文件自带全部辅助函数（dx2 前缀），不依赖 DeviceInfo.swift 里的 private 辅助函数。

extension DeviceInfo {

    // MARK: - 内存（追加到现有“内存”分组末尾）

    /// 内存细分 5 项：活跃 / 非活跃 / 联动 / 空闲 / 内存压力。
    /// host_statistics 调用失败时，全部 5 项都是“未获得数据”。
    static func extraMemoryItems() -> [InfoItem] {
        guard let (stats, pageSize) = dx2ReadVMStatistics() else {
            return [
                InfoItem(label: "活跃内存", value: "未获得数据"),
                InfoItem(label: "非活跃内存", value: "未获得数据"),
                InfoItem(label: "联动内存", value: "未获得数据"),
                InfoItem(label: "空闲内存", value: "未获得数据"),
                InfoItem(label: "内存压力", value: "未获得数据")
            ]
        }
        return [
            InfoItem(label: "活跃内存", value: dx2MemoryGBText(pages: stats.active_count, pageSize: pageSize)),
            InfoItem(label: "非活跃内存", value: dx2MemoryGBText(pages: stats.inactive_count, pageSize: pageSize)),
            InfoItem(label: "联动内存", value: dx2MemoryGBText(pages: stats.wire_count, pageSize: pageSize)),
            InfoItem(label: "空闲内存", value: dx2MemoryGBText(pages: stats.free_count, pageSize: pageSize)),
            InfoItem(label: "内存压力", value: dx2MemoryPressureText(stats: stats))
        ]
    }

    // MARK: - 存储（追加到现有“存储”分组末尾）

    /// 存储细分 3 项：重要用途可用 / 机会性可用 / 文件系统类型。
    static func extraStorageItems() -> [InfoItem] {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityForOpportunisticUsageKey
        ]
        let values = try? rootURL.resourceValues(forKeys: keys)

        let importantText: String
        if let capacity = values?.volumeAvailableCapacityForImportantUsage {
            importantText = dx2StorageGBText(bytes: Int64(capacity))
        } else {
            importantText = "未获得数据"
        }

        let opportunisticText: String
        if let capacity = values?.volumeAvailableCapacityForOpportunisticUsage {
            opportunisticText = dx2StorageGBText(bytes: Int64(capacity))
        } else {
            opportunisticText = "未获得数据"
        }

        return [
            InfoItem(label: "重要用途可用", value: importantText),
            InfoItem(label: "机会性可用", value: opportunisticText),
            // 文件系统类型：没有公开 API 能拿到（不能凭空写 APFS）。
            // 按显示规则，拿不准的写“未获得数据”，不写“不可用”。
            // 注：statfs 公开 C API 的 f_fstypename 理论上能读到（如 "apfs"），
            // 但本机没有 Xcode 无法验证编译和沙盒内是否可用，留给以后再确认。
            InfoItem(label: "文件系统类型", value: "未获得数据")
        ]
    }

    // MARK: - 内存动态值（2 秒定时刷新用）

    /// 内存动态值 5 个，与 extraMemoryItems() 用完全相同的读取逻辑现算。
    /// section 固定为“内存”，label 与静态项一字不差。
    /// 非活跃 / 联动 / 内存压力也在里面（F3）：原先只有活跃和空闲参与动态刷新，
    /// 其余三项开着实时刷新也永远停在首次打开那一刻的值。
    static func extraMemoryDynamicValues() -> [DynamicValue] {
        guard let (stats, pageSize) = dx2ReadVMStatistics() else {
            return [
                DynamicValue(section: "内存", label: "活跃内存", value: "未获得数据"),
                DynamicValue(section: "内存", label: "非活跃内存", value: "未获得数据"),
                DynamicValue(section: "内存", label: "联动内存", value: "未获得数据"),
                DynamicValue(section: "内存", label: "空闲内存", value: "未获得数据"),
                DynamicValue(section: "内存", label: "内存压力", value: "未获得数据")
            ]
        }
        return [
            DynamicValue(section: "内存", label: "活跃内存", value: dx2MemoryGBText(pages: stats.active_count, pageSize: pageSize)),
            DynamicValue(section: "内存", label: "非活跃内存", value: dx2MemoryGBText(pages: stats.inactive_count, pageSize: pageSize)),
            DynamicValue(section: "内存", label: "联动内存", value: dx2MemoryGBText(pages: stats.wire_count, pageSize: pageSize)),
            DynamicValue(section: "内存", label: "空闲内存", value: dx2MemoryGBText(pages: stats.free_count, pageSize: pageSize)),
            DynamicValue(section: "内存", label: "内存压力", value: dx2MemoryPressureText(stats: stats))
        ]
    }

    // MARK: - 辅助函数（本文件自带，dx2 前缀）

    /// 读一次 vm_statistics：host_statistics 失败或页大小无效时返回 nil。
    private static func dx2ReadVMStatistics() -> (stats: vm_statistics_data_t, pageSize: UInt64)? {
        var info = vm_statistics_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_VM_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        guard pageSize > 0 else { return nil }
        return (info, UInt64(pageSize))
    }

    /// 页数换算成 GB 文本（内存按二进制 1 GiB = 1,073,741,824 字节，保留一位小数）。
    private static func dx2MemoryGBText(pages: natural_t, pageSize: UInt64) -> String {
        let bytes = UInt64(pages) * pageSize
        return dx2FormatGiB(bytes: bytes)
    }

    /// 字节数换算成 GB 文本（内存按二进制 1 GiB = 1,073,741,824 字节，保留一位小数）。
    /// V2-H5：en_US_POSIX locale，小数点恒为 "."。
    private static func dx2FormatGiB(bytes: UInt64) -> String {
        return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), Double(bytes) / 1_073_741_824.0)
    }

    /// 字节数换算成 GB 文本（存储按十进制 1 GB = 1,000,000,000 字节，保留一位小数）。
    /// V2-H5：en_US_POSIX locale，小数点恒为 "."。
    private static func dx2StorageGBText(bytes: Int64) -> String {
        return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), Double(bytes) / 1_000_000_000.0)
    }

    /// 内存压力：按 (空闲页 + 非活跃页 + 推测性页) / 总页数 的比例估算，不是系统官方的压力等级。
    /// V2-H7：分子口径与 freeMemory()（DeviceInfo.swift）统一成 free + inactive + speculative，
    /// 并在文案注明口径；分母仍是 free + active + inactive + wire + speculative。
    /// ≥35% → 正常（估算），15%–35% → 偏高（估算），<15% → 紧张（估算）。
    /// 阈值 35%/15% 是估算值（无官方定义），保留“估算”说明。
    private static func dx2MemoryPressureText(stats: vm_statistics_data_t) -> String {
        let free = UInt64(stats.free_count)
        let active = UInt64(stats.active_count)
        let inactive = UInt64(stats.inactive_count)
        let wire = UInt64(stats.wire_count)
        let speculative = UInt64(stats.speculative_count)
        let total = free + active + inactive + wire + speculative
        guard total > 0 else { return "未获得数据" }
        let ratio = Double(free + inactive + speculative) / Double(total)
        if ratio >= 0.35 {
            return "正常（估算）"
        } else if ratio >= 0.15 {
            return "偏高（估算）"
        } else {
            return "紧张（估算）"
        }
    }
}
