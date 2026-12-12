import Foundation

/// 触发结果。静默场景下界面不据此弹窗，仅用于手动点击的轻量反馈、灵动岛与测试。
public enum TriggerOutcome: Sendable {
    case recorded(plan: Plan, feedbacks: [ActionFeedback], event: ActionsExecuted)
    case ignored
}

/// 唯一触发入口：
/// 读启用方案 → 全局防误触判一次 → 按数组顺序遍历触发类动作 →
/// 命中则执行、更新运行态、写记录 → 产出 ActionsExecuted 事件。
/// 本用例不认识通知，取消由 ReminderCoordinator 订阅事件完成。
public struct TriggerPlanUseCase: Sendable {
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let runtimeRepo: any ActionRuntimeRepository
    private let recordRepo: any ExecutionRecordRepository
    private let registry: ActionExecutorRegistry
    private let clock: any ClockProviding
    /// 全局防误触：一次手势被系统连发时的最小间隔（提到按钮层，只判一次）。
    public let minimumInterval: TimeInterval

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        runtimeRepo: any ActionRuntimeRepository,
        recordRepo: any ExecutionRecordRepository,
        registry: ActionExecutorRegistry,
        clock: any ClockProviding = SystemClock(),
        minimumInterval: TimeInterval = 10
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.runtimeRepo = runtimeRepo
        self.recordRepo = recordRepo
        self.registry = registry
        self.clock = clock
        self.minimumInterval = minimumInterval
    }

    @discardableResult
    public func execute() async throws -> TriggerOutcome {
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)

        // 读当前启用方案；未显式选过时回退到列表第一个。
        let plans = try await planRepo.loadAll()
        let activeID = try await activeStore.loadID()
        guard let plan = plans.first(where: { $0.id == activeID }) ?? plans.first else {
            return .ignored
        }

        // 全局防误触：只看当天最近一条记录，一次手势连发只记一次。
        let todayRecords = try await recordRepo.records(on: context.dayKey)
        if let last = todayRecords.last?.timestamp,
           context.now.timeIntervalSince(last) < minimumInterval {
            return .ignored
        }

        var newRecords: [ExecutionRecord] = []
        var feedbacks: [ActionFeedback] = []

        // 按用户看到的配置顺序遍历；提醒动作 channel == .schedule，天然排除。
        for action in plan.actions where action.isEnabled && action.config.channel == .trigger {
            guard let executor = registry.executor(for: action.config.kind) else { continue }

            var runtime = try await runtimeRepo.load(actionID: action.id)
            // 跨天归零：dayKey 不符即视为 0。
            if runtime.dayKey != context.dayKey {
                runtime = ActionRuntime(actionID: action.id, dayKey: context.dayKey, counter: 0)
            }
            guard executor.canExecute(action.config, runtime: runtime, context: context) else {
                continue
            }

            var feedback = executor.execute(action.config, runtime: &runtime, context: context)
            feedback = ActionFeedback(
                actionID: action.id,
                actionName: action.name,
                kind: feedback.kind,
                detail: feedback.detail
            )
            try await runtimeRepo.save(runtime)

            let record = ExecutionRecord(
                planID: plan.id,
                planName: plan.name,
                actionID: action.id,
                actionName: action.name,
                kind: action.config.kind,
                timestamp: context.now,
                dayKey: context.dayKey,
                delta: action.config.kind == .counter ? action.config.step : nil,
                sequence: action.config.kind == .checkIn ? runtime.counter : nil,
                note: action.note,
                // 打卡即定格：写入当时的完整计划配置，供历史完成度判定，不随后续编辑变化。
                planSnapshot: PlanSnapshot(plan: plan, at: context.now)
            )
            newRecords.append(record)
            feedbacks.append(feedback)
        }

        guard !newRecords.isEmpty else { return .ignored }
        try await recordRepo.append(newRecords)
        let event = ActionsExecuted(records: newRecords, dayKey: context.dayKey)
        return .recorded(plan: plan, feedbacks: feedbacks, event: event)
    }
}
