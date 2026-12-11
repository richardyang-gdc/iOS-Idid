import Foundation

/// 调度类动作（提醒）：不参与按钮链路，由方案变更/通知协调器直接调用。
/// 加新调度动作（如定时清理）只新增一个实现，不碰触发协议与 registry。
public protocol ScheduleAction: Sendable {
    var kind: ActionKind { get }

    /// 方案保存或进入前台时，按静态规则重排该提醒的通知。
    /// - Parameters:
    ///   - plan: 当前方案，用于解析被监视动作提醒文本。
    ///   - action: 该提醒动作实例。
    ///   - scheduling: 通知端口（Domain 定义，Data 实现）。
    ///   - context: 当前时间上下文。
    ///   - completedDayKeys: 被监视动作已完成的日期集合，已完成的那天不再排通知。
    ///   - capacity: 本次最多可排条数（64 条全局上限的剩余额度）。
    func reschedule(
        plan: Plan,
        action: ActionInstance,
        scheduling: any NotificationScheduling,
        context: TriggerContext,
        completedDayKeys: Set<String>,
        capacity: Int
    ) async throws

    /// 被监视动作完成时，取消其当天通知。
    func cancelIfMonitored(
        _ event: ActionsExecuted,
        plan: Plan,
        scheduling: any NotificationScheduling
    ) async
}
