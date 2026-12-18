import SwiftUI

/// 计划界面说明：画一个与真实计划页一致的静态示例列表，并在元素上浮编号角标，
/// 下方按编号逐条说明「表示什么 / 如何操作」。纯展示、不依赖任何真实数据或交互。
///
/// 作为「快速指南 > 界面说明」子项的内容嵌入，示例文案写死（走本地化），
/// 与业务列表解耦：以后真实列表改版，只需同步本文件里的示例结构。
struct InterfaceGuideView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "The example below shows what each part of the plan screen means and how to use it."))
                .font(.caption2)
                .foregroundStyle(.secondary)

            exampleCard

            legendList
        }
    }

    // MARK: - 示例卡片（结构与真实计划页一致）

    private var exampleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 工具栏：左上「我的计划 ⌄」、右上「+」
            HStack {
                Text(String(localized: "My plan"))
                    .font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.caption2)
                Spacer()
                Image(systemName: "plus")
                    .font(.body)
            }
            .foregroundStyle(.secondary)

            Divider()

            // 计划名称（①）：角标紧跟名称之后
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(String(localized: "Daily health plan"))
                    .font(.headline)
                badge(1)
            }
            .foregroundStyle(.primary)

            Divider()

            // 动作行 1：已完成
            exampleAction(
                done: true,
                name: String(localized: "After breakfast medication"),
                detail: String(localized: "Breakfast · 08:00–09:00"),
                hasBell: true,
                count: "3/3",
                firstLast: "· 08:05/08:20",
                hasFeeling: true
            )

            // 动作行 2：未完成
            exampleAction(
                done: false,
                name: String(localized: "Midday exercise"),
                detail: "12:00–13:00",
                hasBell: false,
                count: "1/3",
                firstLast: "· 12:30",
                hasFeeling: false
            )

            Divider()

            // 底部操作按钮（⑨）：角标独占上方一行，不压住按钮
            VStack(alignment: .trailing, spacing: 3) {
                badge(9)
                HStack(spacing: 10) {
                    Text(String(localized: "Clear records"))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(.quaternary, lineWidth: 1)
                        }
                    Text(String(localized: "Record this time"))
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                }
                .font(.caption)
                .foregroundStyle(.primary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    /// 一条示例动作行：左侧完成勾 + 名称/小字，右侧计数/首末时间 + 两个图标。
    /// 与真实计划页 `PlanMainView.actionRow` 的排版保持一致：
    /// - 左列标题 `.headline`、小字 `.caption`；
    /// - 右簇计数 / 首末时间统一 `.subheadline.monospacedDigit()`，图标 `.body`；
    /// - 整行按垂直居中排列（右簇中心对齐整行中心，落在标题行与说明行之间），
    ///   不再被编号挤到说明行那一行。
    /// 编号角标 ②③⑤⑥⑦⑧ 仍是同一水平线的浮层：行顶部预留 15pt 标注带，
    /// ② 悬在对勾正上方、③ 在标题行内上移、⑤⑥⑦⑧ 以 overlay 悬在各自元素上方，
    /// 均不占布局宽度，也不遮挡任何功能点。
    private func exampleAction(
        done: Bool,
        name: String,
        detail: String,
        hasBell: Bool,
        count: String,
        firstLast: String,
        hasFeeling: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 4) {
            // 左列与真实计划页 `actionRow` 一致：对勾 +（标题行 / 小字行）。
            // ② 浮在对勾正上方，不占行内宽度，动作名称因此紧跟在完成勾之后。
            HStack(alignment: .center, spacing: 6) {
                Image("DoneCheckmark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(.green)
                    .opacity(done ? 1 : 0)
                    .overlay(alignment: .top) {
                        // 未完成行保留不可见占位，② 与 ③ 按同一基线对齐、同处行顶部标注带。
                        badge(2)
                            .opacity(done ? 1 : 0)
                            .offset(y: -Self.checkBadgeLift)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(name)
                            .font(.headline)
                            .lineLimit(1)
                        badge(3)
                            .offset(y: -Self.leftBadgeLift)
                    }
                    HStack(spacing: 4) {
                        Text(detail)
                        if hasBell {
                            Image(systemName: "bell")
                        }
                        badge(4)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            // ⑤ 记录次数 / ⑥ 首末时间 / ⑦ 感受图标 / ⑧ 手戳图标：
            // 内容与真实界面同字号、同样按整行垂直居中；角标浮在各列正上方。
            HStack(spacing: 3) {
                annotated(5) {
                    Text(count)
                        .font(.subheadline.monospacedDigit())
                }
                annotated(6) {
                    Text(firstLast)
                        .font(.subheadline.monospacedDigit())
                        .lineLimit(1)
                }
                annotated(7) {
                    Image(systemName: hasFeeling ? "heart.text.square.fill" : "heart.text.square")
                        .font(.body)
                        .frame(width: 22, height: 24)
                }
                annotated(8) {
                    Image(systemName: "hand.tap.fill")
                        .font(.body)
                        .frame(width: 22, height: 24)
                }
            }
            .foregroundStyle(.secondary)
        }
        // 行顶部预留标注带（角标浮层占用，不遮挡下方内容）
        .padding(.top, Self.badgeBandHeight)
        .foregroundStyle(.primary)
    }

    /// 右侧紧凑元素：内容固定 24pt 高（让整行垂直居中时各列顶部一致），
    /// 角标不占布局，以 overlay 居中悬在元素正上方，垂直位置与 ②③ 对齐。
    private func annotated(_ number: Int, @ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(height: 24)
            .overlay(alignment: .top) {
                badge(number)
                    .offset(y: -Self.rightBadgeLift)
            }
    }

    // MARK: - 标注带参数

    /// 行顶部为角标预留的高度（收起态不触发上下跳动，纯静态示例）。
    private static let badgeBandHeight: CGFloat = 15
    /// ②③ 在标题行内上移的距离，使角标落在标注带内。
    private static let leftBadgeLift: CGFloat = 15
    /// ② 相对对勾（14pt 框）顶部上移的距离，使角标与 ③ 落在同一水平线。
    private static let checkBadgeLift: CGFloat = 21
    /// ⑤⑥⑦⑧ 相对 24pt 元素框上移的距离（元素框顶部在整行中心 - 12pt）。
    private static let rightBadgeLift: CGFloat = 16

    // MARK: - 编号图例

    private var legendList: some View {
        VStack(alignment: .leading, spacing: 8) {
            legendRow(1, "Plan name", "Tap to enter plan settings.")
            legendRow(2, "Completion check", "A green check means finished today; an empty slot means not yet.")
            legendRow(3, "Action name", "Tap the row to edit this action.")
            legendRow(4, "Detail line", "Shows the note, valid time window, and a bell when a reminder is set.")
            legendRow(5, "Record count", "Recorded / target times, for example 3/3.")
            legendRow(6, "First and last time", "Today's first and last check-in time.")
            legendRow(7, "Feeling icon", "Tap to record how you feel about this action right now.")
            legendRow(
                8,
                "Tap icon",
                "Tap once to record just this action one time. Long press to mark it completed even outside the valid time window; long press again when completed to clear today's check-in record."
            )
            legendRow(9, "Action buttons", "Clear today's records / record this time.")
        }
    }

    private func legendRow(_ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            badge(number)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 编号角标

    private func badge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 9, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(width: 15, height: 15)
            .background(Circle().fill(Color.accentColor))
            .accessibilityHidden(true)
    }
}
