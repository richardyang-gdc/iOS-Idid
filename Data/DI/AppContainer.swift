import Foundation

/// 依赖注入容器。所有层共享同一组协议实现，替换实现只需改这里。
public final class AppContainer: Sendable {
    public static let shared = AppContainer()

    public let planRepo: any PlanRepository
    public let activeStore: any ActivePlanStore
    public let runtimeRepo: any ActionRuntimeRepository
    public let recordRepo: any ExecutionRecordRepository

    public let scheduling: any NotificationScheduling
    public let registry: ActionExecutorRegistry
    public let reminderExecutor: ReminderExecutor
    public let reminderCoordinator: ReminderCoordinator

    public let triggerPlan: TriggerPlanUseCase
    public let managePlan: ManagePlanUseCase
    public let clearRecords: ClearRecordsUseCase

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        scheduling: any NotificationScheduling,
        clock: any ClockProviding = SystemClock()
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.scheduling = scheduling

        let registry = ActionExecutorRegistry([CheckInExecutor(), CounterExecutor()])
        self.registry = registry
        let reminder = ReminderExecutor()
        self.reminderExecutor = reminder
        let coordinator = ReminderCoordinator(
            scheduling: scheduling,
            recordRepo: recordRepo,
            scheduleActions: [reminder]
        )
        self.reminderCoordinator = coordinator

        self.triggerPlan = TriggerPlanUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            runtimeRepo: runtimeRepo,
            recordRepo: recordRepo,
            registry: registry,
            clock: clock
        )
        self.managePlan = ManagePlanUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            coordinator: coordinator,
            clock: clock
        )
        self.clearRecords = ClearRecordsUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            runtimeRepo: runtimeRepo,
            recordRepo: recordRepo,
            coordinator: coordinator,
            clock: clock
        )
    }

    public convenience init() {
        let store = UserDefaultsPlanRepository()
        self.init(
            planRepo: store,
            activeStore: store,
            runtimeRepo: store,
            recordRepo: store,
            scheduling: NotificationScheduler()
        )
    }
}
