import Foundation

/// 触发用例只产出这个事件，不认识通知。
/// 通知协调器订阅它，做「当天被监视动作已完成 → 取消通知」。
public struct ActionsExecuted: Sendable {
    public let records: [ExecutionRecord]
    public let dayKey: String

    public init(records: [ExecutionRecord], dayKey: String) {
        self.records = records
        self.dayKey = dayKey
    }
}
