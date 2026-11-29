import SwiftUI
import UIKit

@main
struct SystemInfoApp: App {
    init() {
        // 电池监控开关只在这里（App 启动、主线程）设一次。
        // 此前 dx1PowerItem 每 2 秒在后台线程设它，是违规的写操作，
        // 已从 dx1PowerItem 里删掉；这里只设一次，之后各处只读 batteryState。
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
