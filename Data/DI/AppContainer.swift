import Foundation

/// 依赖注入容器。所有层共享同一组协议实现，替换实现只需改这里。
public final class AppContainer: Sendable {
    public static let shared = AppContainer()

    public let planRepo: any PlanRepository
    public let activeStore: any ActivePlanStore
    public let runtimeRepo: any ActionRuntimeRepository
    public let recordRepo: any ExecutionRecordRepository
    /// 当日感受仓储。GRDB 与执行记录共用同一个 store 实例。
    public let feelingRepo: any FeelingRepository
    /// 感受照片附件的本地文件存储（Application Support/FeelingPhotos）。
    public let photoStore: FeelingPhotoStore

    public let scheduling: any NotificationScheduling
    public let registry: ActionExecutorRegistry
    public let reminderExecutor: ReminderExecutor
    public let reminderCoordinator: ReminderCoordinator
    /// 提醒刷新的唯一入口：所有会改变 pending 的写操作都经它按当前启用方案重排。
    public let refreshReminders: RefreshRemindersUseCase
    /// 一次性动作过期收口：跨日后自动标记不启用并持久化。
    public let expireOneTimeActions: ExpireOneTimeActionsUseCase

    public let triggerPlan: TriggerPlanUseCase
    /// 单动作打卡：只给指定 actionID 记一次，与 triggerPlan 共用执行器与防连点口径。
    public let recordAction: RecordActionUseCase
    public let managePlan: ManagePlanUseCase
    public let clearRecords: ClearRecordsUseCase
    public let clearEverything: ClearEverythingUseCase

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        feelingRepo: any FeelingRepository,
        photoStore: FeelingPhotoStore = FeelingPhotoStore(),
        scheduling: any NotificationScheduling,
        clock: any ClockProviding = SystemClock()
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.feelingRepo = feelingRepo
        self.photoStore = photoStore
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
        let refreshReminders = RefreshRemindersUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            coordinator: coordinator,
            clock: clock
        )
        self.refreshReminders = refreshReminders
        self.expireOneTimeActions = ExpireOneTimeActionsUseCase(
            planRepo: planRepo,
            refreshReminders: refreshReminders,
            clock: clock
        )

        self.triggerPlan = TriggerPlanUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            runtimeRepo: runtimeRepo,
            recordRepo: recordRepo,
            registry: registry,
            clock: clock
        )
        // 与全局触发共用 registry / clock / 防连点间隔，口径一致。
        self.recordAction = RecordActionUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            runtimeRepo: runtimeRepo,
            recordRepo: recordRepo,
            registry: registry,
            clock: clock,
            minimumInterval: triggerPlan.minimumInterval
        )
        self.managePlan = ManagePlanUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            refreshReminders: refreshReminders
        )
        self.clearRecords = ClearRecordsUseCase(
            planRepo: planRepo,
            activeStore: activeStore,
            runtimeRepo: runtimeRepo,
            recordRepo: recordRepo,
            refreshReminders: refreshReminders,
            clock: clock
        )
        self.clearEverything = ClearEverythingUseCase(
            runtimeRepo: runtimeRepo,
            recordRepo: recordRepo,
            feelingRepo: feelingRepo,
            photoStore: photoStore,
            planRepo: planRepo,
            refreshReminders: refreshReminders
        )
    }

    public convenience init() {
        let userDefaults = UserDefaultsPlanRepository()
        // 执行记录与感受统一落在 Application Support/idid.sqlite。
        // 该目录在 App 沙盒内一定可写；建库/迁移失败属于严重错误，快速失败比静默丢历史安全。
        let databaseURL = Self.databaseURL()
        let grdb: GRDBStore
        do {
            grdb = try GRDBStore(dbURL: databaseURL)
        } catch {
            fatalError("无法初始化历史数据库 \(databaseURL.path): \(error)")
        }
        self.init(
            planRepo: userDefaults,
            activeStore: userDefaults,
            runtimeRepo: userDefaults,
            recordRepo: grdb,
            feelingRepo: grdb,
            photoStore: FeelingPhotoStore(),
            scheduling: NotificationScheduler()
        )
    }

    private static func databaseURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("idid.sqlite")
    }
}
