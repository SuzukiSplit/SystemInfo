import SwiftUI

// MARK: - Liquid Glass 样式（iOS 26+ 真玻璃，低版本系统灰背景回落）
//
// 只用苹果官方接口：SwiftUI .glassEffect()、GlassEffectContainer、
// .buttonStyle(.glass)。所有玻璃调用都包在 if #available(iOS 26, *) 里，
// iOS 16–25 卡片给系统灰背景，不会出现空白或错位。
// 玻璃只加在控件层（按钮、开关卡片、入口），信息行本身保持系统默认样式，
// 不把玻璃当内容背景用。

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
    /// 玻璃卡片：iOS 26+ 在视图背后加一层标准玻璃（圆角矩形，半径 16）；
    /// iOS 16–25 给一个系统灰背景（H18）：原先原样返回、不加任何背景，
    /// 卡片看上去像一行悬空的文字+开关，与下面的列表没有视觉分隔。
    @ViewBuilder
    func applyGlassCard() -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: 16))
        } else {
            self.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    /// 玻璃按钮：iOS 26+ 用系统玻璃按钮样式；低版本保持默认按钮样式。
    @ViewBuilder
    func applyGlassButtonStyle() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self
        }
    }

    /// 底栏收起行为：iOS 26+ 往下滚收起底栏、往回滚展开；
    /// iOS 16–25 没有这个接口，底栏保持常驻，不做任何改动。
    @ViewBuilder
    func tabBarMinimizeBehaviorIfAvailable() -> some View {
        if #available(iOS 26, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }
}
