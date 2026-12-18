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

        // 按用户看到的配置顺序遍历；提醒动作 channel == .schedule，天然排除；
        // 过期的一次性动作（自动标记不启用前的窗口期）按生效日排除，不写历史记录。
        for action in plan.actions where action.isEnabled
            && action.config.channel == .trigger
            && action.isEffective(on: context.dayKey) {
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

/// 单动作精确记录的结果。
public enum RecordActionOutcome: Sendable {
    /// 成功给指定动作落盘一条记录。
    case recorded(plan: Plan, feedback: ActionFeedback, event: ActionsExecuted)
    /// 不满足放行条件，附原因供界面给轻提示。
    case rejected(RejectionReason)
    /// 静默忽略：防连点命中，或动作不存在/不可触发。
    case ignored

    public enum RejectionReason: Sendable {
        /// 有限动作已达上限（已完成）。
        case alreadyDone
        /// 不在星期/时间窗口的有效时段内。
        case outsideWindow
    }
}

/// 单动作打卡：只给指定的 actionID 记一次，不做轮循。
/// 放行条件与灵动岛打卡按钮、TriggerPlanUseCase 完全一致——
/// 星期 + 有效时段 + 上限；无限动作在有效时段内可反复记。
/// 防连点也与全局触发同口径（看当天最近一条记录）。
public struct RecordActionUseCase: Sendable {
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let runtimeRepo: any ActionRuntimeRepository
    private let recordRepo: any ExecutionRecordRepository
    private let registry: ActionExecutorRegistry
    private let clock: any ClockProviding
    /// 与 TriggerPlanUseCase 统一：一次手势连发的最小间隔。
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

    /// - Parameter forced: 长按手戳触发的强制打卡：跳过星期/时段校验，
    ///   一次补足该动作剩余次数直至完成；次数、首末时间等记录口径与普通打卡完全一致。
    @discardableResult
    public func execute(actionID: String, forced: Bool = false) async throws -> RecordActionOutcome {
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)

        // 只在当前启用方案里找该动作，避免跨方案误记；过期的一次性动作同样不可记。
        let plans = try await planRepo.loadAll()
        let activeID = try await activeStore.loadID()
        guard let plan = plans.first(where: { $0.id == activeID }) ?? plans.first,
              let action = plan.actions.first(where: {
                  $0.id == actionID && $0.isEnabled && $0.config.channel == .trigger
                      && $0.isEffective(on: context.dayKey)
              })
        else { return .ignored }

        var runtime = try await runtimeRepo.load(actionID: action.id)
        if runtime.dayKey != context.dayKey {
            runtime = ActionRuntime(actionID: action.id, dayKey: context.dayKey, counter: 0)
        }

        guard let executor = registry.executor(for: action.config.kind) else { return .ignored }

        if forced {
            return try await executeForced(
                action: action,
                plan: plan,
                executor: executor,
                runtime: &runtime,
                context: context
            )
        }

        // 全局防连点：与 TriggerPlanUseCase 同口径，看当天最近一条记录。
        let todayRecords = try await recordRepo.records(on: context.dayKey)
        if let last = todayRecords.last?.timestamp,
           context.now.timeIntervalSince(last) < minimumInterval {
            return .ignored
        }

        // canExecute 只由「星期/时段/上限」三者决定。不满足时按原因拆分：
        // 上限耗尽 → 已完成；排除上限后即为星期/时段问题 → 不在有效时段。
        if !executor.canExecute(action.config, runtime: runtime, context: context) {
            if action.config.isExhausted(counter: runtime.counter) {
                return .rejected(.alreadyDone)
            }
            return .rejected(.outsideWindow)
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
            planSnapshot: PlanSnapshot(plan: plan, at: context.now)
        )
        try await recordRepo.append([record])
        let event = ActionsExecuted(records: [record], dayKey: context.dayKey)
        return .recorded(plan: plan, feedback: feedback, event: event)
    }

    /// 强制完成：跳过星期/时段校验，逐次调用执行器补足剩余次数直至达到完成态
    /// （无限动作只补一次）。每次仍写一条正常 ExecutionRecord，
    /// 因此次数、首末时间、完成度、日历与灵动岛口径都无需特殊处理。
    private func executeForced(
        action: ActionInstance,
        plan: Plan,
        executor: any TriggerActionExecutor,
        runtime: inout ActionRuntime,
        context: TriggerContext
    ) async throws -> RecordActionOutcome {
        // 已达完成态：不再重复补记（无限动作记过一次即完成）。
        if action.config.isExhausted(counter: runtime.counter)
            || (action.config.displayTotal == nil && runtime.counter >= 1) {
            return .rejected(.alreadyDone)
        }

        var records: [ExecutionRecord] = []
        var lastFeedback: ActionFeedback?

        while !action.config.isExhausted(counter: runtime.counter) {
            var feedback = executor.execute(action.config, runtime: &runtime, context: context)
            feedback = ActionFeedback(
                actionID: action.id,
                actionName: action.name,
                kind: feedback.kind,
                detail: feedback.detail
            )
            lastFeedback = feedback
            records.append(ExecutionRecord(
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
                planSnapshot: PlanSnapshot(plan: plan, at: context.now)
            ))
            // 无限动作：补一次即完成，避免循环无上限。
            if action.config.displayTotal == nil { break }
        }

        guard let feedback = lastFeedback, !records.isEmpty else {
            return .rejected(.alreadyDone)
        }
        try await runtimeRepo.save(runtime)
        try await recordRepo.append(records)
        let event = ActionsExecuted(records: records, dayKey: context.dayKey)
        return .recorded(plan: plan, feedback: feedback, event: event)
    }
}
