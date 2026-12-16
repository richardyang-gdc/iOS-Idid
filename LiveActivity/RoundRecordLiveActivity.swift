import ActivityKit
import SwiftUI
import WidgetKit

/// 常驻灵动岛：紧凑态显示 App 图标 + 当前计划名；展开态只显示今日统计与条件打卡按钮。
/// 锁屏卡保留完整动作明细；所有文案与显示开关都来自 ContentState，打卡后只刷新状态。
@main
struct RoundRecordLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RoundRecordAttributes.self) { context in
            lockScreenView(context: context)
        } dynamicIsland: { context in
            let island = DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    planHeader(context: context)
                        .padding(.top, 16)
                }
                // 只有当前确实还能打卡时才显示按钮；全局显示开关仍作为总闸门。
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.showCheckInButton && context.state.expandedCanCheckIn {
                        checkInButton
                            .padding(.top, 16)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 6) {
                        Text(context.state.expandedStatsLine)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        statusIcon(isAllDone: context.state.expandedAllDone)
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                    .accessibilityElement(children: .combine)
                }
            } compactLeading: {
                // 只要定义了自定义内容，紧凑态就只显示自定义文字。
                if !context.state.customText.isEmpty {
                    customTextLine(context.state.customText, font: .caption.weight(.semibold))
                } else {
                    HStack(spacing: 4) {
                        appIcon
                        Text(context.attributes.planName)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                }
            } compactTrailing: {
                // 有自定义内容时右侧留空，避免混入「今日记录 N 次」等进度信息。
                if context.state.customText.isEmpty {
                    if context.state.completed {
                        checkIcon
                    } else if context.state.showProgress {
                        Text(context.state.progressLine)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
            } minimal: {
                if !context.state.customText.isEmpty {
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
            // 统一在 DynamicIsland 级别设置展开态左右边距，避免各 region 各自计算导致两行左边界不一致。
            return island.contentMargins(.horizontal, 30, for: .expanded)
        }
    }

    /// 自定义文字行：空文案不渲染，避免占位空白；单行截断由调用处的 lineLimit 控制。
    @ViewBuilder
    private func customTextLine(_ text: String, font: Font) -> some View {
        if !text.isEmpty {
            Text(text)
                .font(font)
                .lineLimit(1)
        }
    }

    /// 微信同款手势用文本呈现（VS15），保证能被系统强调色着色。
    @ViewBuilder
    private func statusIcon(isAllDone: Bool) -> some View {
        if isAllDone {
            Text("👍\u{FE0E}")
        } else {
            Text("👊\u{FE0E}")
        }
    }

    /// 小尺寸图标来自 Widget target 自己的资源目录，不用 1024 的 AppIcon 原图。
    private var appIcon: some View {
        Image("LiveActivityAppIcon")
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }

    private var checkIcon: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .accessibilityHidden(true)
    }

    /// 系统原生按钮：绑定 LiveActivityIntent，系统在 App 进程后台执行打卡，不打开界面。
    private var checkInButton: some View {
        Button(intent: DoneIntent()) {
            Label(String(localized: "Check in"), systemImage: "hand.tap.fill")
        }
        .accessibilityLabel(Text(String(localized: "Check in")))
    }

    /// 图标 + 计划名：展开态与锁屏卡共用，保证格式一致。
    private func planHeader(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        HStack(spacing: 8) {
            appIcon
            Text(context.attributes.planName)
                .font(.headline)
                .lineLimit(1)
        }
    }

    /// 锁屏卡的动作行 + 进度行：动作名 + 小字（有效时段、次数、首/末打卡时间）。
    @ViewBuilder
    private func actionDetails(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if context.state.showCurrentAction {
                ForEach(context.state.actionRows) { row in
                    lockScreenActionRow(row)
                }
            }
            if context.state.showProgress {
                Text(context.state.progressLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func lockScreenView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                // 顶部：锁屏卡在图标+计划名上方插入自定义文字。
                if context.state.customPosition == .top {
                    customTextLine(context.state.customText, font: .subheadline)
                }
                planHeader(context: context)
                // 动作行 + 进度：与展开态共用，格式一致。
                actionDetails(context: context)
                // 底部：锁屏卡在进度行下方插入自定义文字。
                if context.state.customPosition == .bottom {
                    customTextLine(context.state.customText, font: .caption)
                }
            }
            Spacer(minLength: 8)
            if context.state.showCheckInButton {
                checkInButton
            }
        }
        .padding()
        .activityBackgroundTint(Color.black.opacity(0.6))
    }

    @ViewBuilder
    private func lockScreenActionRow(_ row: LiveActivityActionRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .opacity(row.isDone ? 1 : 0)
                .accessibilityHidden(!row.isDone)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(row.windowText)
                    Text(row.countText)
                        .monospacedDigit()
                    if let timeText = row.timeText {
                        Text("· \(timeText)")
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
