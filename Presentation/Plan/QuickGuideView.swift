import SwiftUI
import RyUI

/// 计划页底部的「快速指南」区块：单一 ⓘ 标题，默认收起；展开后是两个可各自
/// 独立展开 / 收起的子说明（侧边按钮使用说明、界面说明）。
///
/// 三级折叠（父级 + 两个子项）全部用显式 `@State` 绑定 `SmoothCollapse`：
/// 每个点击只切自己的状态，不依赖 `DisclosureGroup` 的内部状态机，避免多层
/// 状态 + 动画叠加时出现「点 A 却展开 B」的错乱。PlanMainView 只在列表末尾
/// 放一个 Section，不感知内部细节。
struct QuickGuideView: View {
    /// 三级折叠共用同一条 spring。关键约束：List cell 的高度变化绝不能包进
    /// `withAnimation`——spring 的过冲会让 List 每帧重新测量行高，表现为卡片
    /// 在展开/收起之间来回震荡。所以状态切换一律「裸」切，动画各自绑在视图上：
    /// 内容折叠由 SmoothCollapse 内部驱动，箭头旋转用 `.animation(value:)` 绑自身。
    /// 两者共用这条曲线，视觉同步且不触发 cell 高度震荡。
    private static let expandSpring = Animation.spring(response: 0.35, dampingFraction: 0.85)

    /// 父级展开态：默认收起。
    @State private var isGuideExpanded = false
    /// 子项 1：侧边按钮使用说明。
    @State private var isSideButtonExpanded = false
    /// 子项 2：界面说明。
    @State private var isInterfaceExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggleButton

            SmoothCollapse(isExpanded: $isGuideExpanded, animation: Self.expandSpring) {
                VStack(alignment: .leading, spacing: 10) {
                    sideButtonGuide
                    interfaceGuide
                }
                .padding(.top, 10)
            }
        }
        // 撑满 Section 可用宽度，保证 toggleButton / childToggle 的整行命中区生效。
        .frame(maxWidth: .infinity, alignment: .leading)
        // 关键：显式上下内边距，让收起态整行内容高度也超过 List 行的 44pt 最小高度。
        // 收起时若内容不足 44pt，List 会把内容在 44pt 内垂直居中（顶部多出约 4pt）；
        // 展开后内容撑高，改为按自然内边距顶部对齐，标题与图标会瞬间上跳约 4pt。
        // 加上 5pt 后收起态行高约 46pt（不再触发 44pt 钳制），标题顶部内边距在
        // 展开/收起两种状态下完全一致，不再上下移动。
        .padding(.vertical, 5)
    }

    // MARK: - 父级标题行

    /// 裸切换状态，不包 withAnimation：List cell 高度变化若进 spring 事务会过冲震荡。
    /// 展开/收起的过渡交给 SmoothCollapse 内部绑在 isExpanded 上的动画驱动。
    private var toggleButton: some View {
        Button {
            isGuideExpanded.toggle()
        } label: {
            Label(
                String(localized: "Quick guide"),
                systemImage: "info.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            // 撑满整行 + 矩形命中区：点击文字外的空白处同样能触发展开/收起。
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 子项 1：侧边按钮使用说明

    private var sideButtonGuide: some View {
        VStack(alignment: .leading, spacing: 0) {
            childToggle(
                title: "Set up the iPhone side Action Button to record with screen off",
                isExpanded: $isSideButtonExpanded
            )
            SmoothCollapse(isExpanded: $isSideButtonExpanded, animation: Self.expandSpring) {
                Text(String(localized: "How to set up silent recording:\n1. Open Settings > Action Button, swipe to Shortcut.\n2. Tap Choose a Shortcut, select IDid's Done shortcut.\n3. Then press and hold the Action Button to record one round."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: - 子项 2：界面说明

    private var interfaceGuide: some View {
        VStack(alignment: .leading, spacing: 0) {
            childToggle(title: "Interface guide", isExpanded: $isInterfaceExpanded)
            SmoothCollapse(isExpanded: $isInterfaceExpanded, animation: Self.expandSpring) {
                InterfaceGuideView()
                    .padding(.top, 6)
            }
        }
    }

    // MARK: - 子项标题行

    /// 子项标题行：一个切自身状态的 Button + 随状态旋转的 chevron。
    /// 每个子项绑定独立的 `@State`，点击命中哪一行就只切哪一行的状态。
    /// 状态裸切（不进 cell 高度事务）；箭头用 `.animation(value:)` 绑自身状态，
    /// 与内容折叠共用同一条 spring，旋转连续不跳变。
    private func childToggle(title: LocalizedStringKey, isExpanded: Binding<Bool>) -> some View {
        Button {
            isExpanded.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                    .animation(Self.expandSpring, value: isExpanded.wrappedValue)
                Text(title)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            // 撑满整行 + 矩形命中区，点击文字外的空白处也能切换该子项。
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
