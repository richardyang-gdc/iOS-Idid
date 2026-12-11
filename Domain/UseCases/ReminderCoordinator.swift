import Foundation

/// 通知协调器：触发用例完全不知道通知存在，本类订阅 ActionsExecuted 做取消，
/// 并在方案保存/进入前台时按静态规则幂等补齐排程。
public final class ReminderCoordinator: Sendable {
    private let scheduling: any NotificationScheduling
    private let recordRepo: any ExecutionRecordRepository
    private let scheduleActions: [ActionKind: any ScheduleAction]

    /// iOS 全 App 共享的 pending 通知硬上限。
    public static let pendingCapacity = 64

    public init(
        scheduling: any NotificationScheduling,
        recordRepo: any ExecutionRecordRepository,
        scheduleActions: [any ScheduleAction]
    ) {
        self.scheduling = scheduling
        self.recordRepo = recordRepo
        self.scheduleActions = Dictionary(
            uniqueKeysWithValues: scheduleActions.map { ($0.kind, $0) }
        )
    }

    /// 被监视动作真实执行成功 → 取消其当天通知。
    public func handle(_ event: ActionsExecuted, plan: Plan) async {
        guard !event.records.isEmpty,
              let executor = scheduleActions[.reminder] else { return }
        await executor.cancelIfMonitored(event, plan: plan, scheduling: scheduling)
    }

    /// 按静态规则重排全部提醒。规则无状态，重算多少次结果都一致。
    /// 先清掉旧的提醒 pending 再按剩余额度分配，避免叠加超限。
    public func rescheduleAll(plan: Plan, context: TriggerContext) async throws {
        let reminders = plan.actions.filter {
            $0.isEnabled && $0.config.kind == .reminder
        }
        guard !reminders.isEmpty else { return }

        let pending = await scheduling.pendingIdentifiers()
        let oldReminderIDs = pending.filter { $0.hasPrefix("idid.reminder.") }
        if !oldReminderIDs.isEmpty {
            await scheduling.cancel(identifiers: oldReminderIDs)
        }

        let freeSlots = max(0, Self.pendingCapacity - (pending.count - oldReminderIDs.count))
        let capacityPerReminder = max(0, freeSlots / reminders.count)

        // 被监视动作已完成的日期：当天不再排通知。
        let allRecords = (try? await recordRepo.allRecords()) ?? []
        var completedByTarget: [String: Set<String>] = [:]
        for record in allRecords {
            completedByTarget[record.actionID, default: []].insert(record.dayKey)
        }

        for reminder in reminders {
            guard let executor = scheduleActions[reminder.config.kind] else { continue }
            guard case .reminder(let targetID, _, _) = reminder.config else { continue }
            let completed = completedByTarget[targetID] ?? []
            try await executor.reschedule(
                plan: plan,
                action: reminder,
                scheduling: scheduling,
                context: context,
                completedDayKeys: completed,
                capacity: capacityPerReminder
            )
        }
    }
}
