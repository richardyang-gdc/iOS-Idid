import ActivityKit
import SwiftUI
import WidgetKit

/// 常驻灵动岛。展开态与锁屏卡共用同一套内容组件与显示判断，
/// 只有系统容器外壳不同（DynamicIsland region vs 普通 VStack）。
/// 紧凑态按灵动岛胶囊形态单独排版，不受卡片两行结构影响。
@main
struct RoundRecordLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RoundRecordAttributes.self) { context in
            lockScreenView(context: context)
        } dynamicIsland: { context in
            let content = LiveActivityContent(state: context.state, planName: context.attributes.planName)
            let island = DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HeaderRow(content: content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        SummaryBlock(state: context.state)
                        if content.showsBottomText {
                            CustomTextRow(text: content.bottomText, font: .caption, icon: content.icon)
                        }
                    }
                    // 只留底部间距；顶部留白由系统 contentMargins 统一控制。
                    .padding(.bottom, 10)
                }
            } compactLeading: {
                compactLeadingView(context: context)
            } compactTrailing: {
                compactTrailingView(context: context)
            } minimal: {
                minimalView(context: context)
            }
            // 左右让两行左边界一致；顶部用系统 contentMargins 避开灵动岛圆角裁切。
            return island
                .contentMargins(.horizontal, 20, for: .expanded)
                .contentMargins(.top, 37, for: .expanded)
        }
    }

    // MARK: - 锁屏卡与展开态共用的容器组装

    /// 锁屏卡：与展开态相同的两行内容，按钮已并入首行 HeaderRow。
    /// 不再使用 HStack + Spacer + 侧边按钮，避免信息被系统高度上限裁切。
    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        let content = LiveActivityContent(state: context.state, planName: context.attributes.planName)
        VStack(alignment: .leading, spacing: 6) {
            HeaderRow(content: content)
            SummaryBlock(state: context.state)
            if content.showsBottomText {
                CustomTextRow(text: content.bottomText, font: .caption, icon: content.icon)
            }
        }
        .padding()
        .activityBackgroundTint(Color.black.opacity(0.6))
    }

    // MARK: - 紧凑态（胶囊形态，与卡片两行结构无关）

    @ViewBuilder
    private func compactLeadingView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        let parts = compactTextParts(context.state.customText)
        let customActive = context.state.customPosition != .disabled && !context.state.customText.isEmpty
        if customActive && !parts.leading.isEmpty {
            HStack(spacing: 2) {
                Image(systemName: context.state.customIcon.symbolName)
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                customTextLine(parts.leading, font: .caption.weight(.semibold))
            }
        } else {
            HStack(spacing: 4) {
                appIcon
                Text(context.attributes.planName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func compactTrailingView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        let parts = compactTextParts(context.state.customText)
        let customActive = context.state.customPosition != .disabled && !context.state.customText.isEmpty
        if customActive && !parts.trailing.isEmpty {
            customTextLine(parts.trailing, font: .caption.weight(.semibold))
        } else if !customActive {
            // 与展开态共用「当前计划全部完成」口径（expandedAllDone 按当前计划配置实时算）。
            // 不用 completed——它依赖历史记录快照，新增动作后快照未变会误判为已完成。
            if context.state.expandedAllDone {
                checkIcon
            } else if context.state.showProgress {
                Text(String(localized: "In progress"))
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func minimalView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        if context.state.customPosition != .disabled && !context.state.customText.isEmpty {
            customTextLine(context.state.customText, font: .caption2)
        } else {
            HStack(spacing: 2) {
                appIcon
                Text(context.attributes.planName)
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
    }

    /// 紧凑态文案拆分：左侧（含提示图标）取前 7 字，第 8 字起全部放右侧。
    private func compactTextParts(_ text: String) -> (leading: String, trailing: String) {
        let chars = Array(text)
        guard chars.count > 7 else { return (text, "") }
        return (String(chars[..<7]), String(chars[7...]))
    }

    @ViewBuilder
    private func customTextLine(_ text: String, font: Font) -> some View {
        if !text.isEmpty {
            Text(text)
                .font(font)
                .lineLimit(1)
        }
    }
}

/// 从 ContentState 派生的显示判断：展开态与锁屏卡共用同一份，避免两态逻辑漂移。
/// 只读纯值，不依赖 ActivityViewContext，便于预览与测试。
private struct LiveActivityContent {
    let state: RoundRecordAttributes.ContentState
    let planName: String

    var showsTopText: Bool { state.customPosition == .top && !state.customText.isEmpty }
    var showsBottomText: Bool { state.customPosition == .bottom && !state.customText.isEmpty }
    var topText: String { state.customText }
    var bottomText: String { state.customText }
    var icon: LiveActivityCustomIcon { state.customIcon }
    /// 按钮显示条件只有这一处：总开关打开，且当前确实还能打卡。
    var showsButton: Bool { state.showCheckInButton && state.expandedCanCheckIn }
}

/// 首行：图标 + 计划名，右侧按需显示打卡按钮；顶部自定义文案在其上方。
/// 5pt 规则：按钮显示时，文字区占满按钮左侧留 5pt 的剩余宽度；
/// 按钮隐藏时，文字区占满整行（受展开态 contentMargins 约束）。
private struct HeaderRow: View {
    let content: LiveActivityContent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if content.showsTopText {
                CustomTextRow(text: content.topText, font: .subheadline, icon: content.icon)
            }
            HStack(alignment: .top, spacing: 5) {
                HStack(spacing: 8) {
                    AppIconView()
                    Text(content.planName)
                        .font(.headline)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if content.showsButton {
                    CheckInButton()
                }
            }
        }
    }
}

/// 带主题色提示图标的自定义文字行，展开态与锁屏卡共用。
private struct CustomTextRow: View {
    let text: String
    let font: Font
    let icon: LiveActivityCustomIcon

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon.symbolName)
                .font(font)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(text)
                .font(font)
                .lineLimit(1)
        }
    }
}

/// 汇总块：今日记录次数（+不限次数小字）与任务统计行（+状态图标）。
/// 展开态与锁屏卡共用，内容、逻辑、图标完全一致。
private struct SummaryBlock: View {
    let state: RoundRecordAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(state.expandedStatsLine)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                StatusIcon(isAllDone: state.expandedAllDone)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(state.recordCountLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                if !state.unlimitedHint.isEmpty {
                    Text(state.unlimitedHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// 微信同款手势：✊ 举拳表示努力加油，👍 表示完成。
private struct StatusIcon: View {
    let isAllDone: Bool

    var body: some View {
        Text(isAllDone ? "👍\u{FE0E}" : "✊\u{FE0E}")
            .font(.caption)
            .foregroundStyle(Color.accentColor)
            .accessibilityHidden(true)
    }
}

/// 系统原生按钮：绑定 LiveActivityIntent，后台执行打卡，不打开界面。
private struct CheckInButton: View {
    var body: some View {
        Button(intent: DoneIntent()) {
            Label(String(localized: "Check in"), systemImage: "hand.tap.fill")
        }
        .accessibilityLabel(Text(String(localized: "Check in")))
    }
}

/// 小尺寸图标来自 Widget target 自己的资源目录，不用 1024 的 AppIcon 原图。
private struct AppIconView: View {
    var body: some View {
        Image("LiveActivityAppIcon")
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }
}

private extension RoundRecordLiveActivity {
    var appIcon: some View { AppIconView() }

    var checkIcon: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .accessibilityHidden(true)
    }
}
