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

    /// 灵动岛展开态统计摘要：主 App 按业务口径算好后交给 Widget 直接显示。
    public struct ExpandedSummary: Sendable {
        public let statsLine: String
        public let allDone: Bool
        public let canCheckIn: Bool
    }

    /// 展开态只显示今日任务统计：
    /// - 还能打卡：有限任务未达标且在有效时段内，或存在有效的无限次数动作。
    /// - 全部完成：所有任务已达标，且当前没有可继续的无限次数动作。
    public static func expandedSummary(
        plan: Plan,
        records: [ExecutionRecord],
        context: TriggerContext
    ) -> ExpandedSummary {
        let counters = ExecutionRecord.counters(from: records)
        let triggers = plan.actions.filter { $0.isEnabled && $0.config.channel == .trigger }
        let weekday = Weekday(calendar: context.calendar, date: context.now)
        var completedTasks = 0
        var canCheckIn = false

        for action in triggers {
            let count = counters[action.id] ?? 0
            if let total = action.config.displayTotal {
                if count >= total { completedTasks += 1 }
                if isAvailableNow(action, weekday: weekday, context: context),
                   !action.config.isExhausted(counter: count) {
                    canCheckIn = true
                }
            } else {
                // 无限次数动作：打一次即计入完成，但只要仍在有效时段就允许继续打卡。
                if count >= 1 { completedTasks += 1 }
                if isAvailableNow(action, weekday: weekday, context: context) {
                    canCheckIn = true
                }
            }
        }

        let totalTasks = triggers.count
        let allDone = totalTasks > 0 && completedTasks >= totalTasks && !canCheckIn
        let statsLine: String
        if allDone {
            let format = NSLocalizedString(
                "Today %lld tasks, all done. Great job",
                bundle: .main,
                comment: "灵动岛展开态：今日任务全部完成"
            )
            statsLine = String(format: format, totalTasks)
        } else {
            let format = NSLocalizedString(
                "Today %lld tasks, %lld done. Keep going",
                bundle: .main,
                comment: "灵动岛展开态：今日任务统计"
            )
            statsLine = String(format: format, totalTasks, completedTasks)
        }

        return ExpandedSummary(statsLine: statsLine, allDone: allDone, canCheckIn: canCheckIn)
    }

    /// 与执行器同口径：星期与有效时段决定是否处于可触发窗口。
    /// 全局防误触间隔不在此判断，否则打卡后按钮会短暂消失。
    private static func isAvailableNow(
        _ action: ActionInstance,
        weekday: Weekday?,
        context: TriggerContext
    ) -> Bool {
        let config = action.config
        if !config.weekdays.isEmpty {
            guard let weekday, config.weekdays.contains(weekday) else { return false }
        }
        if let window = config.window,
           !window.contains(context.now, calendar: context.calendar) {
            return false
        }
        return true
    }

    /// 锁屏动作行：与主页面包使用同一套计数、有效时段、首末时间口径。
    public static func actionRows(plan: Plan, records: [ExecutionRecord]) -> [LiveActivityActionRow] {
        let counters = ExecutionRecord.counters(from: records)
        let times = Dictionary(grouping: records, by: { $0.actionID }).mapValues { entries in
            (first: entries.map(\.timestamp).min(), last: entries.map(\.timestamp).max())
        }

        return plan.actions.compactMap { action in
            guard action.isEnabled, action.config.channel == .trigger else { return nil }
            let count = counters[action.id] ?? 0
            let total = action.config.displayTotal
            let countText: String
            if let total {
                countText = "\(count)/\(total)"
            } else {
                countText = String(format: NSLocalizedString("%lld times", comment: "主页动作计数"), count)
            }
            let windowText = action.config.window?.displayText
                ?? NSLocalizedString("All day", comment: "主页时间窗口")
            let pair = times[action.id]
            let timeText = FeedbackTextFormatter.recordTimeText(first: pair?.first, last: pair?.last)
            // 展开态单行：动作名 · 时段  次数 · 首末时间（无打卡时间时不带尾段）。
            var compactLine = "\(action.name) · \(windowText)  \(countText)"
            if let timeText, !timeText.isEmpty {
                compactLine += "  ·  \(timeText)"
            }
            return LiveActivityActionRow(
                id: action.id,
                name: action.name,
                windowText: windowText,
                countText: countText,
                timeText: timeText,
                isDone: total.map { count >= $0 } ?? (count >= 1),
                compactLine: compactLine
            )
        }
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
