import Foundation

/// 清空整个足印：全部执行记录 + 全部当日感受 + 所有动作运行态归零，并重排提醒。
/// 开发阶段测试用；事实层整体重置，清空后所有页面回到全新状态。
public struct ClearEverythingUseCase: Sendable {
    private let runtimeRepo: any ActionRuntimeRepository
    private let recordRepo: any ExecutionRecordRepository
    private let feelingRepo: any FeelingRepository
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let coordinator: ReminderCoordinator
    private let clock: any ClockProviding

    public init(
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        feelingRepo: any FeelingRepository,
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        coordinator: ReminderCoordinator,
        clock: any ClockProviding = SystemClock()
    ) {
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.feelingRepo = feelingRepo
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.coordinator = coordinator
        self.clock = clock
    }

    public func execute() async throws {
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)

        // 全部计划的所有触发动作运行态归零，跨方案一并清除。
        let plans = try await planRepo.loadAll()
        for plan in plans {
            for action in plan.actions where action.config.channel == .trigger {
                try await runtimeRepo.clear(actionID: action.id)
            }
        }

        try await recordRepo.clearAllRecords()
        try await feelingRepo.clearAllFeelings()

        // 重排激活计划的提醒，避免清空后残留旧排程。
        let activeID = try await activeStore.loadID()
        if let plan = plans.first(where: { $0.id == activeID }) ?? plans.first {
            try await coordinator.rescheduleAll(plan: plan, context: context)
        }
    }
}
