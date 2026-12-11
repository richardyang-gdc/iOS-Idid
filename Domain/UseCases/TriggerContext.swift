import Foundation

/// 触发判定所需的外部上下文；由用例构造，传给各触发执行器。
public struct TriggerContext: Sendable {
    public let now: Date
    public let calendar: Calendar
    public let dayKey: String

    public init(now: Date, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
        self.dayKey = now.dayKey(calendar: calendar)
    }
}
