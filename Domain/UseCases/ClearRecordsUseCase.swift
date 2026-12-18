import Foundation

/// 清空当天执行记录，并把当前启用方案所有动作运行态归零，随后经统一入口补齐提醒排程。
/// 跨方案清空：运行态按 actionID 存储，清空全部即可让所有动作从 0 重新开始。
public struct ClearRecordsUseCase: Sendable {
    private let runtimeRepo: any ActionRuntimeRepository
    private let recordRepo: any ExecutionRecordRepository
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let refreshReminders: RefreshRemindersUseCase
    private let clock: any ClockProviding

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        refreshReminders: RefreshRemindersUseCase,
        clock: any ClockProviding = SystemClock()
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.refreshReminders = refreshReminders
        self.clock = clock
    }

    @discardableResult
    public func execute() async throws -> String {
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)

        // 当前方案所有动作的运行态归零（按 dayKey 写入 0，下次触发即从头计数）。
        let plans = try await planRepo.loadAll()
        let activeID = try await activeStore.loadID()
        let activePlan = plans.first(where: { $0.id == activeID }) ?? plans.first
        if let plan = activePlan {
            for action in plan.actions where action.config.channel == .trigger {
                try await runtimeRepo.clear(actionID: action.id)
            }
        }
        try await recordRepo.clear(dayKey: context.dayKey)

        try await refreshReminders.execute()
        return context.dayKey
    }

    /// 只清除单个动作当天的执行记录并归零其运行态；
    /// 不影响同计划其他动作、历史日期与感受记录，随后按当前启用方案重排提醒。
    public func execute(actionID: String) async throws {
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)
        try await recordRepo.clear(dayKey: context.dayKey, actionID: actionID)
        try await runtimeRepo.clear(actionID: actionID)
        try await refreshReminders.execute()
    }
}
