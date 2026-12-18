import AppIntents
import Foundation

/// 公共入口「Done」：静默触发当前方案，不打开界面、不需要解锁。
/// 遵循 LiveActivityIntent 取得后台启动 Live Activity 的权限：
/// 系统在后台拉起 App 进程执行打卡、取消通知并展示灵动岛反馈，但不打开界面。
struct DoneIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Done"
    static let description = IntentDescription("Silently record one round for the current plan without opening IDid.")

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        // 灵动岛按钮需要在 Widget Extension 中编译出同一个 intent 类型；
        // 但 LiveActivityIntent 的 perform() 由系统在主 App 进程中执行。
        // 因此扩展侧只保留类型壳，真实逻辑只在主 App 编译。
        #if IDID_LIVE_ACTIVITY
        return .result(value: "")
        #else
        let container = AppContainer.shared
        switch try await container.triggerPlan.execute() {
        case .recorded(let plan, let feedbacks, let event):
            // 取消被监视动作的当天通知：与打卡在同一个 perform() 内完成。
            await container.reminderCoordinator.handle(event, plan: plan)

            // 从落盘记录重建当天计数，构造灵动岛纯值 payload。
            let context = TriggerContext(now: Date(), calendar: .current)
            let today = (try? await container.recordRepo.records(on: context.dayKey)) ?? []
            let counters = ExecutionRecord.counters(from: today)
            if let payload = FeedbackPayloadBuilder.build(
                plan: plan,
                feedbacks: feedbacks,
                counters: counters,
                overwrites: FeedbackPayloadBuilder.overwrites(from: feedbacks),
                dayKey: context.dayKey
            ) {
                // 常驻卡只做 update：后台打卡后图标和计划名仍在，进度与动作行刷新。
                await PlanLiveActivityController.sync(
                    plan: plan,
                    payload: payload,
                    settings: LiveActivitySettingsStore.load(),
                    records: today,
                    context: context
                )
            }
            return .result(value: "\(plan.name)")
        case .ignored:
            // 条件不满足时完全静默：不返回值、不提示、不取消通知。
            return .result(value: "")
        }
        #endif
    }
}
