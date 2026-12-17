import Foundation

/// 提醒刷新的唯一编排入口。真相源是「当前启用方案」：
/// 每次都从 activeStore + planRepo 现场解析启用方案，再交给协调器重排，
/// 不接收调用方传入的 plan——从根本上杜绝「保存了非启用方案却重排了它的提醒」。
///
/// 幂等：协调器会先清掉全部旧提醒 pending 再按剩余额度重排，
/// 所以保存、切换、删除、清空、回前台都可以无条件调用。
public struct RefreshRemindersUseCase: Sendable {
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let coordinator: ReminderCoordinator
    private let clock: any ClockProviding

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        coordinator: ReminderCoordinator,
        clock: any ClockProviding = SystemClock()
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.coordinator = coordinator
        self.clock = clock
    }

    /// 按当前启用方案重排提醒。没有任何方案时协调器只清旧 pending，不排新提醒。
    public func execute() async throws {
        let plans = try await planRepo.loadAll()
        let activeID = try await activeStore.loadID()
        let active = plans.first { $0.id == activeID } ?? plans.first
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)
        try await coordinator.rescheduleAll(plan: active, context: context)
    }
}
