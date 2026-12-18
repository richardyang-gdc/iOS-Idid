import Foundation
import XCTest
@testable import iOS_Idid

// MARK: - Test doubles

private actor InMemoryPlanStore: PlanRepository, ActivePlanStore, ActionRuntimeRepository, ExecutionRecordRepository {
    var plans: [Plan] = []
    var activeID: String?
    var runtimes: [String: ActionRuntime] = [:]
    var records: [ExecutionRecord] = []

    func loadAll() async throws -> [Plan] { plans }
    func upsert(_ plan: Plan) async throws {
        if let i = plans.firstIndex(where: { $0.id == plan.id }) { plans[i] = plan }
        else { plans.append(plan) }
    }
    func delete(id: String) async throws { plans.removeAll { $0.id == id } }
    func loadID() async throws -> String? { activeID }
    func saveID(_ id: String) async throws { activeID = id }
    func load(actionID: String) async throws -> ActionRuntime {
        runtimes[actionID] ?? ActionRuntime(actionID: actionID, dayKey: "", counter: 0)
    }
    func save(_ runtime: ActionRuntime) async throws { runtimes[runtime.actionID] = runtime }
    func clear(actionID: String) async throws { runtimes[actionID] = nil }
    func records(on dayKey: String) async throws -> [ExecutionRecord] {
        records.filter { $0.dayKey == dayKey }.sorted { $0.timestamp < $1.timestamp }
    }
    func append(_ newRecords: [ExecutionRecord]) async throws { records.append(contentsOf: newRecords) }
    func allRecords() async throws -> [ExecutionRecord] { records }
    func clear(dayKey: String) async throws { records.removeAll { $0.dayKey == dayKey } }
    func clear(dayKey: String, actionID: String) async throws {
        records.removeAll { $0.dayKey == dayKey && $0.actionID == actionID }
    }
    func clearAllRecords() async throws { records.removeAll() }
}

private actor RecordingScheduler: NotificationScheduling {
    var scheduled: [NotificationRequest] = []
    var cancelled: [String] = []
    var authorized = false

    func requestAuthorization() async -> Bool { authorized = true; return true }
    func schedule(_ request: NotificationRequest) async throws { scheduled.append(request) }
    func cancel(identifiers: [String]) async {
        cancelled.append(contentsOf: identifiers)
        // 真实 NotificationScheduler 调用 removePendingNotificationRequests，
        // pending 列表会立刻少掉这些 ID；桩必须同步语义，否则幂等性测试假失败。
        let removing = Set(identifiers)
        scheduled.removeAll { removing.contains($0.identifier) }
    }
    func pendingIdentifiers() async -> [String] { scheduled.map(\.identifier) }
}

private struct FixedClock: ClockProviding {
    let now: Date
    var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }
}

// MARK: - Tests

final class PlanTests: XCTestCase {
    private func date(_ hour: Int, _ minute: Int = 0, day: Int = 7) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func makeUseCase(
        _ store: InMemoryPlanStore, at now: Date, interval: TimeInterval = 10
    ) -> TriggerPlanUseCase {
        TriggerPlanUseCase(
            planRepo: store, activeStore: store, runtimeRepo: store, recordRepo: store,
            registry: ActionExecutorRegistry([CheckInExecutor(), CounterExecutor()]),
            clock: FixedClock(now: now), minimumInterval: interval
        )
    }

    // 全部触发：一次按钮命中窗口内两个打卡动作，写两条记录，只反馈第一个。
    func testAllTriggeredActionsRecorded() async throws {
        let store = InMemoryPlanStore()
        let a1 = ActionInstance(name: "早餐", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let a2 = ActionInstance(name: "晚餐", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let plan = Plan(name: "吃药", actions: [a1, a2])
        try await store.upsert(plan); try await store.saveID(plan.id)

        let outcome = try await makeUseCase(store, at: date(9, 0), interval: 0).execute()
        guard case .recorded(_, let feedbacks, let event) = outcome else {
            return XCTFail("应全部触发")
        }
        XCTAssertEqual(feedbacks.count, 2)
        XCTAssertEqual(event.records.count, 2)
        XCTAssertEqual(feedbacks.first?.actionName, "早餐")
    }

    // 条件不满足静默：时段外不写记录。
    func testOutsideWindowIgnored() async throws {
        let store = InMemoryPlanStore()
        let window = TimeWindow(startHour: 7, startMinute: 0, endHour: 8, endMinute: 0)!
        let action = ActionInstance(name: "早餐", config: .checkIn(targetRounds: 1, window: window, weekdays: []))
        try await store.upsert(Plan(name: "P", actions: [action]))

        let outcome = try await makeUseCase(store, at: date(12, 0)).execute()
        guard case .ignored = outcome else { return XCTFail("时段外应静默") }
        let all = try await store.allRecords()
        XCTAssertTrue(all.isEmpty)
    }

    // 全局防误触：10 秒内第二次触发忽略。
    func testGlobalDebounce() async throws {
        let store = InMemoryPlanStore()
        let action = ActionInstance(name: "记一次", config: .checkIn(targetRounds: nil, window: nil, weekdays: []))
        try await store.upsert(Plan(name: "P", actions: [action]))

        _ = try await makeUseCase(store, at: date(9, 0)).execute()
        let second = try await makeUseCase(store, at: date(9, 0).addingTimeInterval(5)).execute()
        guard case .ignored = second else { return XCTFail("短间隔应忽略") }
    }

    // 不限轮次：不封顶；但打一次即算完成状态。
    func testUnlimitedCompletesAfterOne() async throws {
        let action = ActionInstance(name: "随手记", config: .checkIn(targetRounds: nil, window: nil, weekdays: []))
        let plan = Plan(name: "P", actions: [action])
        XCTAssertNil(action.config.displayTotal)
        XCTAssertFalse(plan.isComplete(counters: [action.id: 0]), "一次没打不算完成")
        XCTAssertTrue(plan.isComplete(counters: [action.id: 1]), "打一次即完成")
        XCTAssertTrue(plan.isComplete(counters: [action.id: 99]), "无限动作不封顶，多次仍完成")
    }

    // 部分完成判定：所有有上限动作都达上限才算完成。
    func testCompleteRequiresAllFiniteActions() async throws {
        let a1 = ActionInstance(name: "A", config: .checkIn(targetRounds: 2, window: nil, weekdays: []))
        let a2 = ActionInstance(name: "B", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let plan = Plan(name: "P", actions: [a1, a2])
        XCTAssertFalse(plan.isComplete(counters: [a1.id: 2, a2.id: 0]))
        XCTAssertTrue(plan.isComplete(counters: [a1.id: 2, a2.id: 1]))
    }

    // 跨天归零：运行态 dayKey 不符时从 0 开始。
    func testDailyReset() async throws {
        let store = InMemoryPlanStore()
        let action = ActionInstance(name: "A", config: .checkIn(targetRounds: 3, window: nil, weekdays: []))
        try await store.upsert(Plan(name: "P", actions: [action]))
        try await store.save(ActionRuntime(actionID: action.id, dayKey: "2026-12-06", counter: 2))

        _ = try await makeUseCase(store, at: date(9, 0, day: 7)).execute()
        let runtime = try await store.load(actionID: action.id)
        XCTAssertEqual(runtime.counter, 1)
    }

    // 提醒不在按钮链路：只有提醒动作时按按钮静默。
    func testReminderNotInTriggerChain() async throws {
        let store = InMemoryPlanStore()
        let trigger = ActionInstance(name: "A", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let reminder = ActionInstance(name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil))
        try await store.upsert(Plan(name: "P", actions: [trigger, reminder]))

        let outcome = try await makeUseCase(store, at: date(9, 0), interval: 0).execute()
        guard case .recorded(_, let feedbacks, _) = outcome else { return XCTFail("应触发") }
        XCTAssertEqual(feedbacks.count, 1)
        XCTAssertEqual(feedbacks.first?.kind, .checkIn)
    }

    // 提醒三级文本覆盖。
    func testReminderTextFallback() {
        let monitored = ActionInstance(name: "早餐", reminderText: "动作级")
        let plan = Plan(name: "吃药", reminderText: "方案级", actions: [monitored])
        XCTAssertEqual(ReminderTextResolver.resolve(plan: plan, monitored: monitored), "动作级")

        var noActionText = monitored; noActionText.reminderText = nil
        XCTAssertEqual(ReminderTextResolver.resolve(plan: plan, monitored: noActionText), "方案级")
        var noPlanText = plan; noPlanText.reminderText = nil
        XCTAssertEqual(ReminderTextResolver.resolve(plan: noPlanText, monitored: noActionText), "吃药 · 早餐")
    }

    // 确定性通知 ID + 取消挂在被监视动作的真实执行事件上。
    func testReminderCancelOnRecorded() async throws {
        let scheduler = RecordingScheduler()
        let store = InMemoryPlanStore()
        let coordinator = ReminderCoordinator(
            scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()]
        )
        let trigger = ActionInstance(name: "A", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let reminder = ActionInstance(name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil))
        let plan = Plan(name: "P", actions: [trigger, reminder])
        let record = ExecutionRecord(
            planID: plan.id, planName: plan.name, actionID: trigger.id, actionName: "A", kind: .checkIn,
            timestamp: date(9, 0), dayKey: "2026-12-07", delta: nil, sequence: 1
        )
        await coordinator.handle(ActionsExecuted(records: [record], dayKey: "2026-12-07"), plan: plan)
        let expected = ReminderExecutor.identifier(reminderID: reminder.id, dayKey: "2026-12-07")
        let cancelled = await scheduler.cancelled
        XCTAssertTrue(cancelled.contains(expected))
    }

    // 级联删除：删被监视动作时引用它的提醒一并移除。
    // 方案改名与默认提醒文本保存后，重新加载必须是新值（覆盖编辑页「保存」依赖的底层能力）。
    func testPlanNameAndReminderTextPersist() async throws {
        let store = InMemoryPlanStore()
        let scheduler = RecordingScheduler()
        let coordinator = ReminderCoordinator(scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()])
        let refresh = RefreshRemindersUseCase(
            planRepo: store, activeStore: store,
            coordinator: coordinator, clock: FixedClock(now: date(9, 0))
        )
        let manage = ManagePlanUseCase(
            planRepo: store, activeStore: store, refreshReminders: refresh
        )
        let plan = Plan(name: "Old name", reminderText: nil)
        try await store.upsert(plan)

        var edited = plan
        edited.name = "New name"
        edited.reminderText = "Time to take medicine"
        try await manage.save(edited)

        let reloaded = try await store.loadAll().first { $0.id == plan.id }
        XCTAssertEqual(reloaded?.name, "New name")
        XCTAssertEqual(reloaded?.reminderText, "Time to take medicine")
    }

    func testCascadeDeleteReminder() async throws {
        let store = InMemoryPlanStore()
        let scheduler = RecordingScheduler()
        let coordinator = ReminderCoordinator(scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()])
        let refresh = RefreshRemindersUseCase(
            planRepo: store, activeStore: store,
            coordinator: coordinator, clock: FixedClock(now: date(9, 0))
        )
        let manage = ManagePlanUseCase(
            planRepo: store, activeStore: store, refreshReminders: refresh
        )
        let trigger = ActionInstance(name: "A", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let reminder = ActionInstance(name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil))
        let plan = Plan(name: "P", actions: [trigger, reminder])
        try await store.upsert(plan)

        try await manage.deleteAction(actionID: trigger.id, in: plan)
        let updated = try await store.loadAll().first
        XCTAssertEqual(updated?.actions.count, 0)
    }

    // MARK: - 草稿（PlanDraft）

    // 草稿改动不触碰原方案：取消 = 丢弃草稿，存储中的原对象保持原样。
    func testDraftDoesNotMutateOriginalPlan() {
        let trigger = ActionInstance(name: "A", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let reminder = ActionInstance(name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil))
        let plan = Plan(name: "Original", reminderText: "old", actions: [trigger, reminder])

        var draft = PlanDraft(plan: plan)
        draft.name = "Changed"
        draft.reminderText = "new"
        draft.removeTrigger(id: trigger.id)

        XCTAssertEqual(plan.name, "Original")
        XCTAssertEqual(plan.reminderText, "old")
        XCTAssertEqual(plan.actions.count, 2)
        // 草稿里删触发动作时级联删掉了引用它的提醒。
        XCTAssertTrue(draft.actions.isEmpty)
    }

    // 草稿保存：commit 一次性产出最终方案（改名、提醒文本归一化、动作应用）。
    func testDraftCommitProducesFinalPlan() {
        let trigger = ActionInstance(name: "A", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        let oldReminder = ActionInstance(name: "old R", config: .reminder(targetActionID: trigger.id, leadMinutes: 5, sound: nil))
        let plan = Plan(name: "Original", actions: [trigger, oldReminder])

        var draft = PlanDraft(plan: plan)
        draft.setName("  Renamed  ", reminderText: "   ")
        let editedTrigger = ActionInstance(id: trigger.id, name: "A2", config: .checkIn(targetRounds: 2, window: nil, weekdays: []))
        let newReminder = ActionInstance(name: "new R", config: .reminder(targetActionID: trigger.id, leadMinutes: 30, sound: nil))
        draft.apply(action: editedTrigger, reminders: [newReminder])

        let committed = draft.commit(fallbackName: "Original")
        XCTAssertEqual(committed.name, "Renamed")
        XCTAssertNil(committed.reminderText) // 空白归一化为 nil
        XCTAssertEqual(committed.actions.count, 2) // 一个触发 + 一个新提醒，旧的已被替换
        XCTAssertEqual(committed.actions.first?.name, "A2")
        guard case .reminder(let target, let lead, _) = committed.actions.last?.config else {
            return XCTFail("应为提醒")
        }
        XCTAssertEqual(target, editedTrigger.id)
        XCTAssertEqual(lead, 30)
    }

    // 空名回退到原名，避免保存出无名方案。
    func testDraftCommitFallsBackToOriginalName() {
        let plan = Plan(name: "Keep me")
        var draft = PlanDraft(plan: plan)
        draft.name = "   "
        XCTAssertEqual(draft.commit(fallbackName: "Keep me").name, "Keep me")
    }

    // 计数动作按 step 增量累计，不按记录条数累计。
    func testCountersUseDelta() {
        let records = [
            ExecutionRecord(planID: "p", planName: "P", actionID: "a", actionName: "A", kind: .counter,
                            timestamp: date(9, 0), dayKey: "2026-12-07", delta: 2, sequence: nil),
            ExecutionRecord(planID: "p", planName: "P", actionID: "a", actionName: "A", kind: .counter,
                            timestamp: date(10, 0), dayKey: "2026-12-07", delta: 3, sequence: nil)
        ]
        XCTAssertEqual(ExecutionRecord.counters(from: records)["a"], 5)
    }

    // 64 条容量：扣掉其他通知后只按剩余额度排，重复补齐不叠加。
    func testReminderCapacityIsIdempotent() async throws {
        let scheduler = RecordingScheduler()
        let store = InMemoryPlanStore()
        let coordinator = ReminderCoordinator(
            scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()]
        )
        for index in 0..<60 {
            try await scheduler.schedule(NotificationRequest(
                identifier: "other.\(index)", title: "t", body: "b", fireDate: date(9, 0)
            ))
        }
        let window = TimeWindow(startHour: 18, startMinute: 0, endHour: 20, endMinute: 0)!
        let trigger = ActionInstance(
            name: "Dinner",
            config: .checkIn(targetRounds: 1, window: window, weekdays: [])
        )
        let reminder = ActionInstance(
            name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil)
        )
        let plan = Plan(name: "P", actions: [trigger, reminder])
        let context = TriggerContext(now: date(9, 0), calendar: FixedClock(now: date(9, 0)).calendar)

        try await coordinator.rescheduleAll(plan: plan, context: context)
        try await coordinator.rescheduleAll(plan: plan, context: context)

        let ids = await scheduler.pendingIdentifiers()
        let reminderIDs = ids.filter { $0.hasPrefix("idid.reminder.") }
        XCTAssertEqual(reminderIDs.count, 4)
        XCTAssertEqual(Set(reminderIDs).count, 4)
    }

    // 时机基准：开始后 = 窗口开始 + N 分钟；结束前 = 窗口结束 − N 分钟。
    func testReminderTimingAfterStartAndBeforeEnd() async throws {
        let window = TimeWindow(startHour: 8, startMinute: 0, endHour: 9, endMinute: 0)!

        func fireDate(timing: ReminderTiming?) async -> Date? {
            let scheduler = RecordingScheduler()
            let trigger = ActionInstance(
                name: "A", config: .checkIn(targetRounds: 1, window: window, weekdays: [])
            )
            let reminder = ActionInstance(
                name: "R",
                config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil),
                reminderTiming: timing
            )
            let plan = Plan(name: "P", actions: [trigger, reminder])
            let context = TriggerContext(now: date(0, 1), calendar: FixedClock(now: date(0, 1)).calendar)
            try? await ReminderExecutor().reschedule(
                plan: plan, action: reminder, scheduling: scheduler,
                context: context, completedDayKeys: [], capacity: 1
            )
            let requests = await scheduler.scheduled
            return requests.first?.fireDate
        }

        let afterStart = await fireDate(timing: .afterStart)
        let beforeEnd = await fireDate(timing: .beforeEnd)
        let legacy = await fireDate(timing: nil)
        // 开始后 15 分钟 → 08:15
        XCTAssertEqual(afterStart, date(8, 15))
        // 结束前 15 分钟 → 08:45
        XCTAssertEqual(beforeEnd, date(8, 45))
        // 老数据缺字段 → 回退结束前 08:45
        XCTAssertEqual(legacy, date(8, 45))
    }

    // 通知标题固定 App 名，内容才是定义文本，不出现两行重复。
    func testReminderNotificationTitleAndBody() async throws {
        let scheduler = RecordingScheduler()
        let window = TimeWindow(startHour: 8, startMinute: 0, endHour: 9, endMinute: 0)!
        let trigger = ActionInstance(
            name: "A", config: .checkIn(targetRounds: 1, window: window, weekdays: [])
        )
        let reminder = ActionInstance(
            name: "R",
            config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil),
            reminderText: "Time to read"
        )
        let plan = Plan(name: "P", actions: [trigger, reminder])
        let context = TriggerContext(now: date(0, 1), calendar: FixedClock(now: date(0, 1)).calendar)
        try await ReminderExecutor().reschedule(
            plan: plan, action: reminder, scheduling: scheduler,
            context: context, completedDayKeys: [], capacity: 1
        )
        let requests = await scheduler.scheduled
        XCTAssertEqual(requests.first?.title, "I did")
        XCTAssertEqual(requests.first?.body, "Time to read")
    }

    // 老数据 JSON 无 reminderTiming 字段时必须能解码，并按「结束前」回退。
    func testLegacyReminderWithoutTimingDecodes() throws {
        let json = """
        {"id":"a","name":"R","note":"","config":{"reminder":{"targetActionID":"t","leadMinutes":10}},"isEnabled":true}
        """.data(using: .utf8)!
        let action = try JSONDecoder().decode(ActionInstance.self, from: json)
        XCTAssertNil(action.reminderTiming)
        XCTAssertEqual(action.resolvedReminderTiming, .beforeEnd)
    }

    // MARK: - 提醒作用域（只对当前启用方案有效）

    private func makeReminderPlan(window: TimeWindow?) -> (plan: Plan, reminderID: String) {
        let trigger = ActionInstance(
            name: "A", config: .checkIn(targetRounds: 1, window: window, weekdays: [])
        )
        let reminder = ActionInstance(
            name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil)
        )
        return (Plan(name: "P", actions: [trigger, reminder]), reminder.id)
    }

    private func reminderCount(_ scheduler: RecordingScheduler, for reminderID: String) async -> Int {
        let prefix = "\(ReminderCoordinator.reminderIDPrefix)\(reminderID)."
        let ids = await scheduler.pendingIdentifiers()
        return ids.filter { $0.hasPrefix(prefix) }.count
    }

    // 根因 2：保存非启用方案不得把它自己的提醒排进 pending（真相源是启用方案）。
    func testSavingInactivePlanDoesNotPolluteActiveReminders() async throws {
        let scheduler = RecordingScheduler()
        let store = InMemoryPlanStore()
        let coordinator = ReminderCoordinator(
            scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()]
        )
        let refresh = RefreshRemindersUseCase(
            planRepo: store, activeStore: store,
            coordinator: coordinator, clock: FixedClock(now: date(9, 0))
        )
        let manage = ManagePlanUseCase(
            planRepo: store, activeStore: store, refreshReminders: refresh
        )
        let window = TimeWindow(startHour: 18, startMinute: 0, endHour: 20, endMinute: 0)!
        let active = makeReminderPlan(window: window)
        let inactive = makeReminderPlan(window: window)
        try await store.upsert(active.plan)
        try await store.upsert(inactive.plan)
        try await store.saveID(active.plan.id)

        try await refresh.execute()
        let activeBefore = await reminderCount(scheduler, for: active.reminderID)
        let inactiveBefore = await reminderCount(scheduler, for: inactive.reminderID)
        XCTAssertGreaterThan(activeBefore, 0)
        XCTAssertEqual(inactiveBefore, 0)

        // 编辑并保存「未启用」的方案：pending 不应出现它的提醒，当前方案提醒仍在。
        var edited = inactive.plan
        edited.name = "Edited inactive"
        try await manage.save(edited)

        let inactiveAfter = await reminderCount(scheduler, for: inactive.reminderID)
        let activeAfter = await reminderCount(scheduler, for: active.reminderID)
        XCTAssertEqual(inactiveAfter, 0, "保存非启用方案污染了当前 pending")
        XCTAssertGreaterThan(activeAfter, 0, "当前启用方案的提醒应保留")
    }

    // 根因 1：切到没有提醒的方案时，旧 pending 必须被清掉（清理在 guard 之前）。
    func testSwitchToPlanWithoutRemindersClearsStalePending() async throws {
        let scheduler = RecordingScheduler()
        let store = InMemoryPlanStore()
        let coordinator = ReminderCoordinator(
            scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()]
        )
        let refresh = RefreshRemindersUseCase(
            planRepo: store, activeStore: store,
            coordinator: coordinator, clock: FixedClock(now: date(9, 0))
        )
        let manage = ManagePlanUseCase(
            planRepo: store, activeStore: store, refreshReminders: refresh
        )
        let window = TimeWindow(startHour: 18, startMinute: 0, endHour: 20, endMinute: 0)!
        let withReminder = makeReminderPlan(window: window)
        let withoutReminder = Plan(
            name: "Without",
            actions: [ActionInstance(name: "B", config: .checkIn(targetRounds: 1, window: nil, weekdays: []))]
        )
        try await store.upsert(withReminder.plan)
        try await store.upsert(withoutReminder)
        try await store.saveID(withReminder.plan.id)

        try await refresh.execute()
        let withReminderCount = await reminderCount(scheduler, for: withReminder.reminderID)
        XCTAssertGreaterThan(withReminderCount, 0)

        try await manage.activate(id: withoutReminder.id)
        let remaining = await scheduler.pendingIdentifiers().filter {
            $0.hasPrefix(ReminderCoordinator.reminderIDPrefix)
        }
        XCTAssertTrue(remaining.isEmpty, "切到无提醒方案后旧 pending 应被清空")
    }

    // 根因 1 边界：没有任何启用方案时，重排也要清掉全部旧提醒 pending。
    func testRescheduleWithNoPlanClearsAllReminderPending() async throws {
        let scheduler = RecordingScheduler()
        let store = InMemoryPlanStore()
        let coordinator = ReminderCoordinator(
            scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()]
        )
        let context = TriggerContext(
            now: date(9, 0), calendar: FixedClock(now: date(9, 0)).calendar
        )
        try await scheduler.schedule(NotificationRequest(
            identifier: "\(ReminderCoordinator.reminderIDPrefix)old.2026-12-07",
            title: "t", body: "b", fireDate: date(9, 0)
        ))
        let before = await scheduler.pendingIdentifiers()
        XCTAssertEqual(before.count, 1)

        try await coordinator.rescheduleAll(plan: nil, context: context)
        let after = await scheduler.pendingIdentifiers()
        XCTAssertTrue(after.isEmpty, "没有启用方案时应清空全部旧提醒 pending")
    }

    // MARK: - 一次性动作（「不重复」）

    // 过期的一次性动作不再触发，也不写历史记录；生效日当天的仍正常。
    func testExpiredOneTimeActionIgnored() async throws {
        let store = InMemoryPlanStore()
        let expired = ActionInstance(
            name: "过期", config: .checkIn(targetRounds: 1, window: nil, weekdays: []),
            oneTimeDayKey: "2026-12-06"
        )
        let today = ActionInstance(
            name: "当日", config: .checkIn(targetRounds: 1, window: nil, weekdays: []),
            oneTimeDayKey: "2026-12-07"
        )
        let plan = Plan(name: "P", actions: [expired, today])
        try await store.upsert(plan)
        try await store.saveID(plan.id)

        let outcome = try await makeUseCase(store, at: date(9, 0, day: 7), interval: 0).execute()
        guard case .recorded(_, let feedbacks, let event) = outcome else {
            return XCTFail("当日一次性动作应触发")
        }
        XCTAssertEqual(feedbacks.map(\.actionID), [today.id])
        XCTAssertEqual(event.records.map(\.actionID), [today.id])

        let recordUseCase = RecordActionUseCase(
            planRepo: store, activeStore: store, runtimeRepo: store, recordRepo: store,
            registry: ActionExecutorRegistry([CheckInExecutor(), CounterExecutor()]),
            clock: FixedClock(now: date(9, 0, day: 7)), minimumInterval: 0
        )
        let expiredOutcome = try await recordUseCase.execute(actionID: expired.id, forced: true)
        guard case .ignored = expiredOutcome else {
            return XCTFail("过期动作长按也不应记入历史")
        }
    }

    // 跨日后自动把过期的一次性动作标记为不启用，幂等；生效日当天与普通重复动作不受影响。
    func testExpireOneTimeActionsMarksDisabledAndKeepsToday() async throws {
        let store = InMemoryPlanStore()
        let scheduler = RecordingScheduler()
        let coordinator = ReminderCoordinator(
            scheduling: scheduler, recordRepo: store, scheduleActions: [ReminderExecutor()]
        )
        let refresh = RefreshRemindersUseCase(
            planRepo: store, activeStore: store,
            coordinator: coordinator, clock: FixedClock(now: date(9, 0, day: 7))
        )
        let expire = ExpireOneTimeActionsUseCase(
            planRepo: store, refreshReminders: refresh, clock: FixedClock(now: date(9, 0, day: 7))
        )
        let expired = ActionInstance(
            name: "过期", config: .checkIn(targetRounds: 1, window: nil, weekdays: []),
            oneTimeDayKey: "2026-12-06"
        )
        let today = ActionInstance(
            name: "当日", config: .checkIn(targetRounds: 1, window: nil, weekdays: []),
            oneTimeDayKey: "2026-12-07"
        )
        let repeating = ActionInstance(
            name: "每天", config: .checkIn(targetRounds: 1, window: nil, weekdays: [])
        )
        let plan = Plan(name: "P", actions: [expired, today, repeating])
        try await store.upsert(plan)
        try await store.saveID(plan.id)

        let changed = try await expire.execute()
        XCTAssertTrue(changed)
        let updated = try await store.loadAll().first
        XCTAssertEqual(updated?.actions.first(where: { $0.id == expired.id })?.isEnabled, false)
        XCTAssertEqual(updated?.actions.first(where: { $0.id == today.id })?.isEnabled, true)
        XCTAssertEqual(updated?.actions.first(where: { $0.id == repeating.id })?.isEnabled, true)

        let changedAgain = try await expire.execute()
        XCTAssertFalse(changedAgain, "已收口后再次执行不应重复写存储")
    }

    // 一次性动作的提醒只在生效日当天排程，不排未来日期；过期后不排。
    func testOneTimeReminderSchedulesOnlyEffectiveDay() async throws {
        let scheduler = RecordingScheduler()
        let window = TimeWindow(startHour: 8, startMinute: 0, endHour: 9, endMinute: 0)!
        let trigger = ActionInstance(
            name: "A", config: .checkIn(targetRounds: 1, window: window, weekdays: []),
            oneTimeDayKey: "2026-12-07"
        )
        let reminder = ActionInstance(
            name: "R", config: .reminder(targetActionID: trigger.id, leadMinutes: 15, sound: nil),
            reminderTiming: .afterStart
        )
        let plan = Plan(name: "P", actions: [trigger, reminder])
        let context = TriggerContext(now: date(0, 1, day: 7), calendar: FixedClock(now: date(0, 1, day: 7)).calendar)
        try await ReminderExecutor().reschedule(
            plan: plan, action: reminder, scheduling: scheduler,
            context: context, completedDayKeys: [], capacity: 10
        )
        let scheduled = await scheduler.scheduled
        XCTAssertEqual(scheduled.count, 1)
        XCTAssertEqual(
            scheduled.first?.identifier,
            ReminderExecutor.identifier(reminderID: reminder.id, dayKey: "2026-12-07")
        )

        // 过期后（生效日为昨天）不再排程。
        let expiredScheduler = RecordingScheduler()
        var expired = plan
        expired.actions[0].oneTimeDayKey = "2026-12-06"
        try await ReminderExecutor().reschedule(
            plan: expired, action: reminder, scheduling: expiredScheduler,
            context: context, completedDayKeys: [], capacity: 10
        )
        let expiredScheduled = await expiredScheduler.scheduled
        XCTAssertTrue(expiredScheduled.isEmpty)
    }

    // 历史过滤：停用 / 过期动作的记录不进入足印，快照同步剔除，完成度不被拖成部分完成。
    func testHistoryHidesDisabledAndExpiredActions() {
        let a = ActionInstance(
            name: "重复", config: .checkIn(targetRounds: 1, window: nil, weekdays: [])
        )
        let b = ActionInstance(
            name: "一次性", config: .checkIn(targetRounds: 1, window: nil, weekdays: []),
            isEnabled: false, oneTimeDayKey: "2026-12-06"
        )
        let c = ActionInstance(
            name: "手动停用", config: .checkIn(targetRounds: 1, window: nil, weekdays: []),
            isEnabled: false
        )
        let aEnabled = a
        var bEnabled = b; bEnabled.isEnabled = true
        var cEnabled = c; cEnabled.isEnabled = true
        let recordedPlan = Plan(name: "P", actions: [aEnabled, bEnabled, cEnabled])
        let currentPlan = Plan(name: "P", actions: [a, b, c])
        let snapshot = PlanSnapshot(plan: recordedPlan, at: date(9, 0, day: 6))
        let records = [a, b, c].map { action in
            ExecutionRecord(
                planID: currentPlan.id, planName: currentPlan.name,
                actionID: action.id, actionName: action.name, kind: .checkIn,
                timestamp: date(9, 0, day: 6), dayKey: "2026-12-06",
                delta: nil, sequence: 1, planSnapshot: snapshot
            )
        }
        let visible = ExecutionRecord.visibleInHistory(records, plans: [currentPlan], todayKey: "2026-12-07")
        XCTAssertEqual(visible.map(\.actionID), [a.id])
        XCTAssertEqual(visible.first?.planSnapshot?.actions.map(\.actionID), [a.id])
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: visible), .full)
    }
}
