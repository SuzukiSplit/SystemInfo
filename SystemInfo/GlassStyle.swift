import SwiftUI

// MARK: - Liquid Glass 样式（全面液态玻璃化，2026-12-06）
//
// 玻璃加在所有卡片和面板上，不只控件层：
//   · MWPanel 全部默认玻璃（BatteryDetailView.swift 的 useGlass 默认 true）；
//   · 实时刷新开关卡片、分享按钮、底栏也走玻璃。
//   · 设备标签是 insetGrouped 原生列表，信息行本身不套玻璃（内容行套玻璃
//     伤可读性，苹果自己的设置 App 也不这么干）。
// 只用苹果官方接口：SwiftUI .glassEffect()、GlassEffectContainer、
// .buttonStyle(.glass)。所有玻璃调用都包在 if #available(iOS 26, *) 里。
// iOS 16–25 没有真玻璃，用 .ultraThinMaterial 模拟磨砂玻璃——
// 在你 iOS 17.2.1 的机子上也能看到玻璃效果，不再是系统灰底回落。
// iOS 26+ 编译后底栏自动是悬浮玻璃胶囊外观（MiniWatts 同款，不用自己画），
// 所以底栏的磨砂背景只加在 iOS 26 以下。

/// 有玻璃就包一层 GlassEffectContainer，没有就原样返回内容。
/// 多个相邻的玻璃元素放进同一个容器，渲染、融合才一致。
struct GlassEffectContainerIfAvailable<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    /// 玻璃卡片：iOS 26+ 在视图背后加一层标准玻璃；
    /// iOS 16–25 用超薄磨砂材质模拟（圆角默认 16，面板传 18，与原来
    /// 纯色卡片的圆角一致）。低版本分支加 1pt 描边，是为了在浅色背景上
    /// 也有边界，和原来纯色卡片的做法一致；真玻璃自带边缘高光，不加描边。
    @ViewBuilder
    func applyGlassCard(cornerRadius: CGFloat = 16) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
    }

    /// 玻璃按钮：iOS 26+ 用系统玻璃按钮样式；
    /// iOS 16–25 在图标外加一圈磨砂圆底（目前只有 ShareButton 一个用法）。
    @ViewBuilder
    func applyGlassButtonStyle() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self
                .padding(6)
                .background(.ultraThinMaterial, in: Circle())
        }
    }

    /// 玻璃底栏：iOS 26 以下给底栏加磨砂背景；iOS 26+ 不动它，
    /// 编译后底栏自动是悬浮玻璃胶囊外观。
    @ViewBuilder
    func applyGlassTabBar() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            self.toolbarBackground(.ultraThinMaterial, for: .tabBar)
        }
    }
}
