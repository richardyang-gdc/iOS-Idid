import ActivityKit
import SwiftUI
import WidgetKit

/// 打卡反馈实时活动：锁屏 + 灵动岛胶囊/展开两态。
/// 文案由共享 FeedbackTextFormatter 算好存在 attributes 里，Widget 只读纯文本。
/// @main 声明 Widget 扩展入口——缺了它系统只显示 app 图标占位。
@main
struct RoundRecordLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RoundRecordAttributes.self) { context in
            lockScreenView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                // 展开态：主体 + 方案级进度副行。
                DynamicIslandExpandedRegion(.bottom) {
                    expandedView(context: context)
                }
            } compactLeading: {
                // 胶囊左侧只放方案名 + 动作名；勾只在右侧出现一次。
                Text(context.attributes.capsuleTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            } compactTrailing: {
                checkIcon
            } minimal: {
                checkIcon
            }
        }
    }

    private var checkIcon: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.green)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func expandedView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                checkIcon
                Text(context.attributes.expandedDetail)
                    .font(.headline)
                    .lineLimit(2)
            }
            Text(context.attributes.progressLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func lockScreenView(context: ActivityViewContext<RoundRecordAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                checkIcon
                Text(context.attributes.expandedDetail)
                    .font(.headline)
                    .lineLimit(2)
            }
            Text(context.attributes.progressLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding()
        .activityBackgroundTint(Color.black.opacity(0.6))
        .accessibilityElement(children: .combine)
    }
}
