import SwiftUI

/// 单入口根视图：底部胶囊双 tab（计划 / 历史），点击与左右滑动切换。
/// 参照 iOS「健康」App：胶囊内每项图标在上、文字在下；高亮用淡入淡出，页面横滑。
///
/// tab 栏用 .overlay 悬浮在页面上（而非 .safeAreaInset），内容通铺到屏幕底部、
/// 从半透明胶囊后透过，避免「内容区 + 独立 tab 条」的上下界线。
/// 各页面自行加底部 contentMargins 防止最后一行被悬浮 tab 遮挡。
///
/// 注意：视图体刻意拆成多个小属性与子视图。SwiftUI 修饰符链过长时，
/// 编译器类型推断会超时（"unable to type-check in reasonable time"）。
struct AppRootView: View {
    fileprivate enum Tab: Int, CaseIterable, Identifiable {
        case plan = 0
        case history = 1

        var id: Int { rawValue }

        var iconName: String {
            switch self {
            case .plan: return "square.stack.3d.up"
            case .history: return "calendar"
            }
        }

        var title: String {
            switch self {
            case .plan: return String(localized: "Plans")
            case .history: return String(localized: "History")
            }
        }
    }

    private let container: AppContainer
    @State private var selection: Tab = .plan
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(container: AppContainer = .shared) {
        self.container = container
    }

    var body: some View {
        ZStack {
            // 整屏通铺浅灰（与 List 内容区同色）并延伸到状态栏/底部安全区，
            // 让顶部状态栏区、内容区、tab 后面连成一片，消除上下两条颜色界线。
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()

            TabView(selection: $selection) {
                planPage
                historyPage
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // bottomLeading：覆盖层只贴合胶囊那一小块，右侧不铺视图，
            // 横滑手势自然穿透；无需 allowsHitTesting 开关（那会连胶囊点击一起关掉）。
            .overlay(alignment: .bottomLeading) { tabBar }
        }
    }

    // MARK: - 分页（各自独立，减轻 body 的推断负担）

    private var planPage: some View {
        PlanMainView(
            viewModel: PlanViewModel(container: container),
            container: container
        )
        .tag(Tab.plan)
    }

    private var historyPage: some View {
        CalendarView(container: container)
            .tag(Tab.history)
    }

    // MARK: - 底部胶囊 tab

    private var tabBar: some View {
        // 只做胶囊本身，不用 HStack+Spacer 铺满整条屏幕宽：
        // 覆盖层宽度=胶囊宽度，胶囊右侧没有视图，横滑切页手势不受阻。
        // 不要再给父层加 .allowsHitTesting(false)——它会连胶囊点击一起关掉，
        // 且子层的 .allowsHitTesting(true) 无法覆盖祖先已关闭的命中测试。
        HStack(spacing: 2) {
            ForEach(Tab.allCases) { tab in
                tabButton(for: tab)
            }
        }
        .padding(5)
        // 毛玻璃材质：ultraThin 比 regular 更通透，接近健康 App 的半透明悬浮胶囊。
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.leading, 16)
        .padding(.bottom, 10)
    }

    private func tabButton(for tab: Tab) -> some View {
        TabButton(
            tab: tab,
            isSelected: selection == tab,
            action: { select(tab) }
        )
    }

    private var tabAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.28)
    }

    private func select(_ tab: Tab) {
        withAnimation(tabAnimation) {
            selection = tab
        }
    }
}

/// 单个 tab 按钮。把颜色 / 背景 / 无障碍特征抽成显式类型的属性，
/// 避免编译器在同一表达式里推断多个 overloaded 修饰符。
private struct TabButton: View {
    let tab: AppRootView.Tab
    let isSelected: Bool
    let action: () -> Void

    /// 淡入淡出用的固定动画。刻意不依赖「减弱动态效果」开关：
    /// 跨淡入淡出（crossfade）是非运动效果，Apple 指南允许在减弱动态效果下保留；
    /// 若跟着 reduceMotion 变 nil，用户开了该开关就完全看不到渐变。
    private static let highlightAnimation: Animation = .easeInOut(duration: 0.25)

    var body: some View {
        Button(action: action) {
            content
        }
        .buttonStyle(.plain)
        .foregroundStyle(foreground)
        .background(selectionBackground)
        .contentShape(Capsule())
        .accessibilityAddTraits(traits)
        .accessibilityLabel(Text(tab.title))
        // 动画挂在按钮本身、以 isSelected 为触发值：
        // 不能挂在父容器以 selection 为值——子视图是 let 常量参数，
        // 父视图重建会按「初始渲染」处理，不播放动画，表现为直接跳变。
        .animation(Self.highlightAnimation, value: isSelected)
    }

    private var content: some View {
        VStack(spacing: 4) {
            Image(systemName: tab.iconName)
                .font(.system(size: 22, weight: .medium))
            Text(tab.title)
                .font(.caption.weight(.medium))
        }
        .frame(width: 84, height: 54)
    }

    /// 健康 App 风格：选中=蓝色图标+蓝字，未选中=黑色图标+黑字。
    private var foreground: Color {
        isSelected ? Color.accentColor : .primary
    }

    /// 选中底色是浅灰圆角块（健康 App 风格），未选中透明。
    /// 刻意不用蓝色实心块——那样会和「已完成」绿勾等语义色抢视觉。
    /// 高亮块常驻只改透明度：选中淡入、未选中淡出。
    /// 不用 matchedGeometryEffect 的位移滑动——点击时它偶发不生效（顿一下）；
    /// opacity 由本按钮上 .animation(value: isSelected) 驱动，点击/横滑都渐变。
    private var selectionBackground: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.15))
            .opacity(isSelected ? 1 : 0)
    }

    private var traits: AccessibilityTraits {
        isSelected ? .isSelected : []
    }
}
