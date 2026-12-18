import Foundation

/// 把领域触发结果转成灵动岛纯值 payload。
/// 依赖 Domain 与 LiveActivity 的纯值类型，只在主 App 编译。
public enum FeedbackPayloadBuilder {
    public static func build(
        plan: Plan,
        feedbacks: [ActionFeedback],
        counters: [String: Int],
        overwrites: [String: Int] = [:],
        dayKey: String? = nil
    ) -> FeedbackPayload? {
        guard let first = feedbacks.first else { return nil }

        let merged = counters.merging(overwrites) { _, new in new }
        let triggers = plan.actions.filter { action in
            guard action.isEnabled, action.config.channel == .trigger else { return false }
            if let dayKey { return action.isEffective(on: dayKey) }
            return true
        }
        var done = 0
        var total = 0
        var hasFinite = false
        for action in triggers {
            guard let limit = action.config.displayTotal else { continue }
            hasFinite = true
            total += limit
            done += min(merged[action.id] ?? 0, limit)
        }
        let unlimited = triggers
            .filter { $0.config.displayTotal == nil }
            .reduce(0) { $0 + (merged[$1.id] ?? 0) }

        return FeedbackPayload(
            planName: plan.name,
            actionName: first.actionName,
            detailText: detailText(for: first),
            completed: plan.isComplete(counters: merged, onDayKey: dayKey),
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
        /// 今日已记录次数行，展开态与锁屏卡共用。
        public let recordCountLine: String
        /// 存在不限次数动作时的附加说明；否则为空串。
        public let unlimitedHint: String
    }

    /// 展开态只显示今日任务统计：
    /// - 还能打卡（canCheckIn）：有限任务未达标且在有效时段内，或存在有效的无限次数动作。只控制打卡按钮。
    /// - 全部完成（allDone）：所有任务已达标（有限到达上限、无限打 1 次即完成）。控制打勾/👍与「很棒」文案。
    ///   两者独立：无限动作打 1 次即算完成，但仍可继续打卡。
    public static func expandedSummary(
        plan: Plan,
        records: [ExecutionRecord],
        context: TriggerContext
    ) -> ExpandedSummary {
        let counters = ExecutionRecord.counters(from: records)
        let triggers = plan.actions.filter {
            $0.isEnabled && $0.config.channel == .trigger && $0.isEffective(on: context.dayKey)
        }
        let weekday = Weekday(calendar: context.calendar, date: context.now)
        var completedTasks = 0
        var canCheckIn = false
        /// 存在处于有效时段内的不限次数动作：打卡按钮与不限次数提示共用这一次判断。
        var hasAvailableUnlimited = false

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
                    hasAvailableUnlimited = true
                }
            }
        }

        let totalTasks = triggers.count
        // 全部完成只看是否所有任务达标；无限动作打 1 次即达标。
        // 不再用 !canCheckIn 否定完成态：能否继续打卡由 canCheckIn 独立控制，两者互不干扰。
        let allDone = totalTasks > 0 && completedTasks >= totalTasks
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

        // 今日已记录次数：按当前计划的打卡记录条数，每打一次 +1。
        let recordCount = records.filter { $0.planID == plan.id }.count
        let countFormat = NSLocalizedString(
            "Recorded %lld times today",
            bundle: .main,
            comment: "灵动岛：今日已记录次数"
        )
        let recordCountLine = String(format: countFormat, recordCount)
        // 存在处于有效时段内的不限次数动作时，附一行小字提示仍可继续打卡。
        // 与打卡按钮共用同一次有效时段判断：不在有效时段内则不显示。
        let unlimitedHint = hasAvailableUnlimited
            ? NSLocalizedString(
                "Unlimited tasks can keep checking in",
                bundle: .main,
                comment: "灵动岛：不限次数动作提示"
            )
            : ""

        return ExpandedSummary(
            statsLine: statsLine,
            allDone: allDone,
            canCheckIn: canCheckIn,
            recordCountLine: recordCountLine,
            unlimitedHint: unlimitedHint
        )
    }

    /// 与执行器同口径：星期与有效时段决定是否处于可触发窗口。
    /// 全局防误触间隔不在此判断，否则打卡后按钮会短暂消失。
    private static func isAvailableNow(
        _ action: ActionInstance,
        weekday: Weekday?,
        context: TriggerContext
    ) -> Bool {
        let config = action.config
        // 一次性动作只在生效日当天可用（不参与星期循环）。
        if let oneTimeDayKey = action.oneTimeDayKey {
            guard oneTimeDayKey == context.dayKey else { return false }
        } else if !config.weekdays.isEmpty {
            guard let weekday, config.weekdays.contains(weekday) else { return false }
        }
        if let window = config.window,
           !window.contains(context.now, calendar: context.calendar) {
            return false
        }
        return true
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
