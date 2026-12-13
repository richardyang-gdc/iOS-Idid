import Foundation

/// 计数执行器：星期 + 时段 + 上限判定，每次累加 step。
/// 每日归零由运行态 dayKey 处理，跨天读取时视为 0。
public struct CounterExecutor: TriggerActionExecutor, Sendable {
    public let kind: ActionKind = .counter

    public init() {}

    public func canExecute(
        _ config: ActionConfig,
        runtime: ActionRuntime,
        context: TriggerContext
    ) -> Bool {
        guard case .counter(_, let target, let window, let weekdays) = config else {
            return false
        }
        if !weekdays.isEmpty,
           let weekday = Weekday(calendar: context.calendar, date: context.now),
           !weekdays.contains(weekday) {
            return false
        }
        if let window, !window.contains(context.now, calendar: context.calendar) {
            return false
        }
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
        guard case .counter(let step, let target, _, _) = config else {
            return ActionFeedback(actionName: "", kind: .counter, detail: .counter(value: runtime.counter, completed: false))
        }
        runtime.counter += max(1, step)
        let value = runtime.counter
        let completed = target.map { value >= $0 } ?? true  // 无限目标：记一次即完成
        return ActionFeedback(
            actionName: "",
            kind: .counter,
            detail: .counter(value: value, completed: completed)
        )
    }
}
