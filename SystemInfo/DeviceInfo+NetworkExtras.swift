import Foundation
import Darwin
import SystemConfiguration
import CoreTelephony

// MARK: - 网络扩展项
//
// 追加到现有“网络”分组末尾的 6 项。
// 只用 iOS 16 能用的公开 API；拿不到的项一律返回“不可用”，绝不崩溃、绝不编假数据。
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
    /// 没有 entitlement 会返回 nil → 显示“不可用”。
    private static func dx3WiFiSSID() -> String {
        guard let info = CNCopyCurrentNetworkInfo("en0" as CFString) as? [String: Any],
              let ssid = info[kCNNetworkInfoKeySSID as String] as? String,
              !ssid.isEmpty else {
            return "不可用"
        }
        return ssid
    }

    // MARK: - IPv6 地址

    /// 第一个非回环接口的 IPv6 地址（getifaddrs 遍历，公开 C API）。
    /// 跳过回环接口 lo0；没有 → “不可用”。
    private static func dx3IPv6Address() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "不可用"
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
        return "不可用"
    }

    // MARK: - DNS 服务器

    /// DNS 服务器（libresolv 的 res_ninit，公开 C API）。
    /// res_ninit 返回非 0 或没有 DNS → “不可用”。
    /// 注意：res_state 在 Swift 里是 UnsafeMutablePointer<__res_state> 的别名，
    /// 所以 res_ninit / res_nclose 的实际签名是 res_ninit(_ statp: res_state) -> Int32
    /// 和 res_nclose(_ statp: res_state) -> Void，传 &state 即可。
    /// 用完要 res_nclose 释放（只在 res_ninit 成功后调用）。
    private static func dx3DNSServers() -> String {
        var state = __res_state()
        guard res_ninit(&state) == 0 else {
            return "不可用"
        }
        defer { res_nclose(&state) }

        let count = Int(state.nscount)
        guard count > 0 else {
            return "不可用"
        }

        // nsaddr_list 在 Swift 里是 (sockaddr_in, sockaddr_in, sockaddr_in) 元组，
        // 不能直接下标，须先 withMemoryRebound 成 sockaddr_in 数组再按下标取。
        let servers: [String] = withUnsafePointer(to: &state.nsaddr_list) { listPtr in
            listPtr.withMemoryRebound(to: sockaddr_in.self, capacity: count) { addrPtr in
                (0..<count).compactMap { index -> String? in
                    var sin = addrPtr[index]
                    guard sin.sin_family == sa_family_t(AF_INET) else {
                        return nil
                    }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    let result = withUnsafePointer(to: &sin.sin_addr) { addrInPtr in
                        inet_ntop(AF_INET, addrInPtr, &buffer, socklen_t(buffer.count))
                    }
                    guard result != nil else {
                        return nil
                    }
                    let ip = String(cString: buffer)
                    return ip.isEmpty ? nil : ip
                }
            }
        }
        guard !servers.isEmpty else {
            return "不可用"
        }
        return servers.joined(separator: "、")
    }

    // MARK: - MAC 地址

    /// en0 接口的 MAC 地址（getifaddrs 遍历找 AF_LINK 地址，公开 C API）。
    /// 从 sockaddr_dl 的 sdl_data + sdl_nlen 处取 6 字节，拼成 XX:XX:XX:XX:XX:XX。
    /// iOS 7 起系统会返回占位值 02:00:00:00:00:00，读到占位值或读不到都显示“不可用”，
    /// 不要把占位值当成真地址显示。
    private static func dx3MACAddress() -> String {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "不可用"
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
                    return "不可用"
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
                    return "不可用"
                }
                return mac
            }
            ptr = interface.ifa_next
        }
        return "不可用"
    }

    // MARK: - 运营商

    /// 运营商（CTTelephonyNetworkInfo().serviceSubscriberCellularProviders，CoreTelephony）。
    /// 这个 API 在 iOS 16 已废弃但仍可调用，取第一个 CTCarrier 的 carrierName。
    /// 取不到或为空 → “不可用”。
    private static func dx3CarrierName() -> String {
        let info = CTTelephonyNetworkInfo()
        guard let providers = info.serviceSubscriberCellularProviders,
              let carrierName = providers.values.first?.carrierName,
              !carrierName.isEmpty else {
            return "不可用"
        }
        return carrierName
    }
}
