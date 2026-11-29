import Foundation
import Darwin
import SystemConfiguration
// CaptiveNetwork 在新 SDK 里是独立子模块，光 import SystemConfiguration 导不进来
// CNCopyCurrentNetworkInfo / kCNNetworkInfoKeySSID，必须显式 import 这个子模块。
import SystemConfiguration.CaptiveNetwork
import CoreTelephony

// MARK: - 网络扩展项
//
// 追加到现有“网络”分组末尾的 6 项。
// 只用 iOS 16 能用的公开 API；绝不崩溃、绝不编假数据。
// 显示文案规则（2026-11-29）：没有权限 →“没有权限”；没拿到数据、但能用 →“未获得数据”；
// “不可用”只留给真正没有这项能力/接口的情况（如没有公开 API）。
// 本文件内的辅助函数一律以 dx3 开头，避免和其他文件重名。
// DeviceInfo.swift 里 private 的辅助函数这里看不到、也用不了，所以需要的辅助函数都在本文件内定义。

extension DeviceInfo {

    /// 追加到现有“网络”分组末尾的 6 项
    static func extraNetworkItems() -> [InfoItem] {
        return [
            InfoItem(label: "Wi-Fi 名称", value: dx3WiFiSSID()),
            InfoItem(label: "IPv6 地址", value: dx3IPv6Address()),
            InfoItem(label: "DNS 服务器", value: dx3DNSServers()),
            InfoItem(label: "MAC 地址", value: dx3MACAddress()),
            InfoItem(label: "运营商", value: dx3CarrierName()),
            // 蜂窝信号强度要私有 API（CTGetSignalStrength）才能拿，公开 API 没有，
            // 所以这里直接返回“不可用”，不编假数据。
            InfoItem(label: "蜂窝信号强度", value: "不可用")
        ]
    }

    // MARK: - Wi-Fi 名称

    /// Wi-Fi 名称（CNCopyCurrentNetworkInfo，公开 API）。
    /// iOS 13 起需要 com.apple.developer.networking.wifi-info entitlement，
    /// 没有 entitlement 会返回 nil → 显示“没有权限”。
    /// 注意：这个权限是 entitlement 能力类的，运行时弹窗给不了（唯一例外），
    /// 只能等工程配了 entitlement 才能拿到。
    private static func dx3WiFiSSID() -> String {
        guard let info = CNCopyCurrentNetworkInfo("en0" as CFString) as? [String: Any],
              let ssid = info[kCNNetworkInfoKeySSID as String] as? String,
              !ssid.isEmpty else {
            return "没有权限"
        }
        return ssid
    }

    // MARK: - IPv6 地址

    /// 第一个非回环接口的 IPv6 地址（getifaddrs 遍历，公开 C API）。
    /// 跳过回环接口 lo0；没有 → “未获得数据”。
    private static func dx3IPv6Address() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "未获得数据"
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let name = String(cString: interface.ifa_name)
            if name != "lo0", let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET6) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil, 0,
                    NI_NUMERICHOST
                )
                if result == 0 {
                    let ip = String(cString: hostname)
                    if !ip.isEmpty {
                        return ip
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return "未获得数据"
    }

    // MARK: - DNS 服务器

    /// DNS 服务器（读 /etc/resolv.conf，解析 nameserver 行）。
    /// 原先用 libresolv 的 res_ninit / __res_state，但 iOS 的 Swift 里导不出
    /// resolv.h 这几个符号（__res_state、res_ninit、res_nclose 均不在作用域），
    /// 改读系统 DNS 配置文件：沙盒 App 可读，读不到或没有 nameserver 行 → “未获得数据”。
    /// 返回多个时用“、”连接，去重，顺序按文件里的顺序。
    private static func dx3DNSServers() -> String {
        guard let content = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) else {
            return "未获得数据"
        }
        var servers: [String] = []
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("nameserver") else { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let ip = String(parts[1])
            if !ip.isEmpty && !servers.contains(ip) {
                servers.append(ip)
            }
        }
        guard !servers.isEmpty else {
            return "未获得数据"
        }
        return servers.joined(separator: "、")
    }

    // MARK: - MAC 地址

    /// en0 接口的 MAC 地址（getifaddrs 遍历找 AF_LINK 地址，公开 C API）。
    /// 从 sockaddr_dl 的 sdl_data + sdl_nlen 处取 6 字节，拼成 XX:XX:XX:XX:XX:XX。
    /// iOS 7 起系统会返回占位值 02:00:00:00:00:00，读到占位值或读不到都显示“没有权限”，
    /// 不要把占位值当成真地址显示（真地址是系统按隐私策略扣下的，不是没有这项能力）。
    private static func dx3MACAddress() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "没有权限"
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let name = String(cString: interface.ifa_name)
            if name == "en0", let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK) {
                var sdl = addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee }
                // sdl_data 只有 12 字节，sdl_nlen 偏移 + 6 字节不能越界；地址长度应为 6
                guard sdl.sdl_alen == 6, Int(sdl.sdl_nlen) + 6 <= 12 else {
                    return "没有权限"
                }
                // sdl_data 在 Swift 里是 12 个 CChar 的元组，不能直接下标，
                // 须先 withMemoryRebound 成 UInt8 数组再按 sdl_nlen 偏移取。
                let bytes: [UInt8] = withUnsafePointer(to: &sdl.sdl_data) { dataPtr in
                    dataPtr.withMemoryRebound(to: UInt8.self, capacity: 12) { rawPtr in
                        (0..<6).map { rawPtr[Int(sdl.sdl_nlen) + $0] }
                    }
                }
                let mac = bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
                guard mac != "02:00:00:00:00:00" else {
                    return "没有权限"
                }
                return mac
            }
            ptr = interface.ifa_next
        }
        return "没有权限"
    }

    // MARK: - 运营商

    /// 运营商（CTTelephonyNetworkInfo().serviceSubscriberCellularProviders，CoreTelephony）。
    /// 这个 API 在 iOS 16 已废弃但仍可调用；双卡时把各卡运营商都列出来（去重、用“、”连接），
    /// 不只取字典里顺序不保证的第一个（F5）。
    /// 取不到或为空 → “未获得数据”。
    private static func dx3CarrierName() -> String {
        let info = CTTelephonyNetworkInfo()
        guard let providers = info.serviceSubscriberCellularProviders else {
            return "未获得数据"
        }
        var names: [String] = []
        for carrier in providers.values {
            if let name = carrier.carrierName, !name.isEmpty, !names.contains(name) {
                names.append(name)
            }
        }
        guard !names.isEmpty else {
            return "未获得数据"
        }
        return names.joined(separator: "、")
    }
}
