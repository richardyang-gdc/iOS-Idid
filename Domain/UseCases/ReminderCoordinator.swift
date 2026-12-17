import Foundation

/// 通知协调器：触发用例完全不知道通知存在，本类订阅 ActionsExecuted 做取消，
/// 并在方案变更/进入前台时按静态规则幂等补齐排程。
/// 重排入口统一由 RefreshRemindersUseCase 调用，避免各写入方传错方案。
public final class ReminderCoordinator: Sendable {
    private let scheduling: any NotificationScheduling
    private let recordRepo: any ExecutionRecordRepository
    private let scheduleActions: [ActionKind: any ScheduleAction]

    /// iOS 全 App 共享的 pending 通知硬上限。
    public static let pendingCapacity = 64
    /// 本 App 提醒通知 identifier 的公共前缀，用于整批清理旧 pending。
    public static let reminderIDPrefix = "idid.reminder."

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
    ///
    /// 关键时序：先无条件清掉全部旧提醒 pending，再看有没有方案/提醒需要排。
    /// 清理必须在所有 guard 之前——否则当方案没有提醒、或根本没有启用方案时，
    /// 上一版方案残留的 pending 会继续弹出，违反「提醒只对当前启用方案有效」。
    ///
    /// - Parameter plan: 当前启用方案；nil 表示没有启用方案，此时只清旧 pending。
    public func rescheduleAll(plan: Plan?, context: TriggerContext) async throws {
        let pending = await scheduling.pendingIdentifiers()
        let oldReminderIDs = pending.filter { $0.hasPrefix(Self.reminderIDPrefix) }
        if !oldReminderIDs.isEmpty {
            await scheduling.cancel(identifiers: oldReminderIDs)
        }

        guard let plan else { return }
        let reminders = plan.actions.filter {
            $0.isEnabled && $0.config.kind == .reminder
        }
        guard !reminders.isEmpty else { return }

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
