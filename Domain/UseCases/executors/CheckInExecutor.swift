import Foundation

/// 打卡执行器：星期 + 时段 + 轮数上限判定，每次记 1 轮。
public struct CheckInExecutor: TriggerActionExecutor, Sendable {
    public let kind: ActionKind = .checkIn

    public init() {}

    public func canExecute(
        _ config: ActionConfig,
        runtime: ActionRuntime,
        context: TriggerContext
    ) -> Bool {
        guard case .checkIn(let target, let window, let weekdays) = config else {
            return false
        }
        // 星期：空集合 = 每天允许。
        if !weekdays.isEmpty,
           let weekday = Weekday(calendar: context.calendar, date: context.now),
           !weekdays.contains(weekday) {
            return false
        }
        // 时段：nil = 全天。
        if let window, !window.contains(context.now, calendar: context.calendar) {
            return false
        }
        // 轮数上限：nil = 不限。
        if let target, runtime.counter >= target {
            return false
        }
        return true
    }

    public func execute(
        _ config: ActionConfig,
        runtime: inout ActionRuntime,
        context: TriggerContext
    ) -> ActionFeedback {
        runtime.counter += 1
        let round = runtime.counter
        let completed: Bool
        if case .checkIn(let target, _, _) = config, let target {
            completed = round >= target
        } else {
            completed = true  // 无限轮次：打一次即完成
        }
        return ActionFeedback(
            actionName: "",
            kind: .checkIn,
            detail: .checkIn(round: round, completed: completed)
        )
    }
}
