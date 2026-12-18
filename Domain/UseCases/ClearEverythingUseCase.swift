import Foundation

/// 清空整个足印：全部执行记录 + 全部当日感受 + 所有动作运行态归零，并重排提醒。
/// 开发阶段测试用；事实层整体重置，清空后所有页面回到全新状态。
public struct ClearEverythingUseCase: Sendable {
    private let runtimeRepo: any ActionRuntimeRepository
    private let recordRepo: any ExecutionRecordRepository
    private let feelingRepo: any FeelingRepository
    private let photoStore: FeelingPhotoStore
    private let planRepo: any PlanRepository
    private let refreshReminders: RefreshRemindersUseCase

    public init(
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        feelingRepo: any FeelingRepository,
        photoStore: FeelingPhotoStore,
        planRepo: any PlanRepository,
        refreshReminders: RefreshRemindersUseCase
    ) {
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.feelingRepo = feelingRepo
        self.photoStore = photoStore
        self.planRepo = planRepo
        self.refreshReminders = refreshReminders
    }

    public func execute() async throws {
        // 全部计划的所有触发动作运行态归零，跨方案一并清除。
        let plans = try await planRepo.loadAll()
        for plan in plans {
            for action in plan.actions where action.config.channel == .trigger {
                try await runtimeRepo.clear(actionID: action.id)
            }
        }

        try await recordRepo.clearAllRecords()
        try await feelingRepo.clearAllFeelings()
        try await feelingRepo.clearAllActionFeelings()
        photoStore.deleteAll()

        // 经统一入口重排，避免清空后残留旧排程；真相源取当前启用方案。
        try await refreshReminders.execute()
    }
}
