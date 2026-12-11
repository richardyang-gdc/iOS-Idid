import Foundation

/// 清空当天执行记录，并把所有动作运行态归零，随后补齐提醒排程。
/// 跨方案清空：运行态按 actionID 存储，清空全部即可让所有动作从 0 重新开始。
public struct ClearRecordsUseCase: Sendable {
    private let runtimeRepo: any ActionRuntimeRepository
    private let recordRepo: any ExecutionRecordRepository
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let coordinator: ReminderCoordinator
    private let clock: any ClockProviding

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        coordinator: ReminderCoordinator,
        clock: any ClockProviding = SystemClock()
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.coordinator = coordinator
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

        if let plan = activePlan {
            try await coordinator.rescheduleAll(plan: plan, context: context)
        }
        return context.dayKey
    }
}
