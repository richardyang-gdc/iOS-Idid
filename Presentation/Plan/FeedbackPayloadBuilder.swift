import Foundation

/// 把领域触发结果转成灵动岛纯值 payload。
/// 依赖 Domain 与 LiveActivity 的纯值类型，只在主 App 编译。
public enum FeedbackPayloadBuilder {
    public static func build(
        plan: Plan,
        feedbacks: [ActionFeedback],
        counters: [String: Int],
        overwrites: [String: Int] = [:]
    ) -> FeedbackPayload? {
        guard let first = feedbacks.first else { return nil }

        let merged = counters.merging(overwrites) { _, new in new }
        var done = 0
        var total = 0
        var hasFinite = false
        for action in plan.actions where action.isEnabled && action.config.channel == .trigger {
            guard let limit = action.config.displayTotal else { continue }
            hasFinite = true
            total += limit
            done += min(merged[action.id] ?? 0, limit)
        }
        let unlimited = plan.actions
            .filter { $0.isEnabled && $0.config.channel == .trigger && $0.config.displayTotal == nil }
            .reduce(0) { $0 + (merged[$1.id] ?? 0) }

        return FeedbackPayload(
            planName: plan.name,
            actionName: first.actionName,
            detailText: detailText(for: first),
            completed: plan.isComplete(counters: merged),
            doneCount: done,
            totalCount: hasFinite ? total : nil,
            unlimitedRecorded: unlimited
        )
    }

    /// 展开态始终显示本轮短句；只有整个方案完成时，Formatter 才收敛成「已完成」。
    private static func detailText(for feedback: ActionFeedback) -> String? {
        switch feedback.detail {
        case .checkIn(let round, _):
            return String(format: NSLocalizedString("round %lld", comment: "轮次短句"), round)
        case .counter(let value, _):
            return String(format: NSLocalizedString("total %lld", comment: "累计短句"), value)
        }
    }

    /// 从本轮反馈构造精确覆盖值；actionID 为空的执行器结果不参与覆盖。
    public static func overwrites(from feedbacks: [ActionFeedback]) -> [String: Int] {
        var result: [String: Int] = [:]
        for feedback in feedbacks where !feedback.actionID.isEmpty {
            switch feedback.detail {
            case .checkIn(let round, _): result[feedback.actionID] = round
            case .counter(let value, _): result[feedback.actionID] = value
            }
        }
        return result
    }
}
