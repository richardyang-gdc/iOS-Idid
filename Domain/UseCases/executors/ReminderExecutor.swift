import Foundation

/// 提醒动作：调度类，不进 registry、不参与按钮链路。
/// 按静态循环规则把未来窗口内的通知批量预排；取消挂在被监视动作的真实执行事件上。
public struct ReminderExecutor: ScheduleAction, Sendable {
    public let kind: ActionKind = .reminder

    /// 确定性通知 ID：排程和取消算出同一个 ID 才能命中。
    /// 带提醒自身 ID，同一被监视动作挂多个提醒时互不覆盖。
    public static func identifier(reminderID: String, dayKey: String) -> String {
        "\(ReminderCoordinator.reminderIDPrefix)\(reminderID).\(dayKey)"
    }

    public init() {}

    public func reschedule(
        plan: Plan,
        action: ActionInstance,
        scheduling: any NotificationScheduling,
        context: TriggerContext,
        completedDayKeys: Set<String>,
        capacity: Int
    ) async throws {
        guard case .reminder(let targetActionID, let leadMinutes, let sound) = action.config else {
            return
        }
        guard action.isEnabled else { return }

        // 被监视动作：提供窗口与星期；找不到说明配置悬空，静默跳过。
        guard let monitored = plan.actions.first(where: { $0.id == targetActionID }) else {
            return
        }
        // 被监视动作停用（未启动）或一次性动作已不在生效日时，挂在其上的提醒不再排程；
        // rescheduleAll 会先清掉全部旧 pending 再重排，所以这里跳过即等于取消。
        guard monitored.isEnabled,
              monitored.isEffective(on: context.now.dayKey(calendar: context.calendar)) else {
            return
        }
        guard let window = monitored.config.window else {
            // 全天动作没有明确的开始/结束时刻，无法按「开始后 / 结束前 N 分钟」计算，跳过。
            return
        }
        // 时机基准：老数据缺 reminderTiming 时 resolvedReminderTiming 回退「结束前」。
        let timing = action.resolvedReminderTiming
        let weekdays = monitored.config.weekdays
        // 文本优先级：提醒自身 > 被监视动作 > 方案 > 默认（方案名 · 动作名）。
        let text = ReminderTextResolver.resolve(plan: plan, monitored: monitored, reminder: action)
        guard capacity > 0 else { return }

        // 近端优先：从今天起逐日推进，填满额度为止（容量算法，评审 A2）。
        let calendar = context.calendar
        let today = context.now
        var scheduled = 0
        for offset in 0..<60 {
            guard scheduled < capacity,
                  let day = calendar.date(byAdding: .day, value: offset, to: today) else {
                break
            }
            if let weekday = Weekday(calendar: calendar, date: day),
               !weekdays.isEmpty, !weekdays.contains(weekday) {
                continue
            }
            let dayKey = day.dayKey(calendar: calendar)
            // 一次性动作只在生效日当天排提醒，不排未来日期。
            if let oneTimeDayKey = monitored.oneTimeDayKey, dayKey != oneTimeDayKey {
                continue
            }
            if completedDayKeys.contains(dayKey) { continue }
            // 开始后 = 窗口开始 + N 分钟；结束前 = 窗口结束 − N 分钟。
            let anchor: Date?
            switch timing {
            case .afterStart: anchor = window.startDate(on: day, calendar: calendar)
            case .beforeEnd: anchor = window.endDate(on: day, calendar: calendar)
            }
            let offset = timing == .afterStart ? leadMinutes : -leadMinutes
            guard let anchor,
                  let fireDate = calendar.date(byAdding: .minute, value: offset, to: anchor),
                  fireDate > today else {
                continue
            }

            let request = NotificationRequest(
                identifier: Self.identifier(reminderID: action.id, dayKey: dayKey),
                // 标题固定用 App 名；内容才是定义文本，避免标题/内容两行重复。
                title: "I did",
                body: text,
                fireDate: fireDate,
                sound: sound
            )
            try await scheduling.schedule(request)
            scheduled += 1
        }
    }

    public func cancelIfMonitored(
        _ event: ActionsExecuted,
        plan: Plan,
        scheduling: any NotificationScheduling
    ) async {
        // 每条真实执行记录对应一个被监视动作；取消监视它的所有提醒在该天的通知。
        var ids: [String] = []
        for record in event.records {
            let related = plan.actions.filter { reminder in
                guard case .reminder(let targetID, _, _) = reminder.config else { return false }
                return targetID == record.actionID
            }
            ids.append(contentsOf: related.map { reminder in
                Self.identifier(reminderID: reminder.id, dayKey: record.dayKey)
            })
        }
        guard !ids.isEmpty else { return }
        await scheduling.cancel(identifiers: ids)
    }
}
