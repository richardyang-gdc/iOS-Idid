import Foundation
import UIKit

/// 主屏视图模型：持有当前方案、当天进度与记录，编排触发/清空/排程。
/// 不直接访问存储实现，全部经 AppContainer 的用例。
@MainActor
public final class PlanViewModel: ObservableObject {
    public struct ActionProgress: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let note: String
        public let count: Int
        public let total: Int?
        public let timeWindowText: String
        /// 该动作是否挂了至少一个提醒（供主页小字行显示铃铛）。
        public let hasReminder: Bool
        /// 当天该动作第一次打卡时刻；nil = 今天还没有记录。
        public let firstRecordAt: Date?
        /// 当天该动作最后一次打卡时刻；nil = 今天还没有记录。
        public let lastRecordAt: Date?

        public var isDone: Bool {
            guard let total else { return count >= 1 }  // 无限动作：打一次即完成
            return count >= total
        }
    }

    public struct Snapshot: Sendable {
        public let plan: Plan?
        public let allPlans: [Plan]
        public let actions: [ActionProgress]
        public let todayRecords: [ExecutionRecord]
        public let doneCount: Int
        public let totalCount: Int?
        public let unlimitedRecorded: Int
        public let allComplete: Bool

        public static let empty = Snapshot(
            plan: nil, allPlans: [], actions: [], todayRecords: [],
            doneCount: 0, totalCount: nil, unlimitedRecorded: 0, allComplete: false
        )
    }

    @Published public private(set) var snapshot: Snapshot = .empty
    @Published public private(set) var toast: String?
    @Published public private(set) var isBusy = false

    private let container: AppContainer
    private let clock: any ClockProviding

    public init(container: AppContainer, clock: any ClockProviding = SystemClock()) {
        self.container = container
        self.clock = clock
    }

    // MARK: - 加载

    public func reload() async {
        do {
            let plans = try await container.planRepo.loadAll()
            let activeID = try await container.activeStore.loadID()
            let plan = plans.first(where: { $0.id == activeID }) ?? plans.first
            let context = TriggerContext(now: clock.now, calendar: clock.calendar)
            let records = try await container.recordRepo.records(on: context.dayKey)

            let counters = ExecutionRecord.counters(from: records)
            // 一次分组同时取当天首末打卡时刻，避免为两个字段各遍历一遍。
            let recordTimes = Dictionary(grouping: records, by: { $0.actionID })
                .mapValues { entries in
                    (first: entries.map(\.timestamp).min(), last: entries.map(\.timestamp).max())
                }
            var actionProgress: [ActionProgress] = []
            var done = 0
            var total = 0
            var hasFinite = false
            var unlimitedRecorded = 0

            if let plan {
                // 被提醒监视的动作 ID 集合：任一提醒的 targetActionID 命中即为「有提醒」。
                let remindedIDs = Set(plan.actions.compactMap { action -> String? in
                    guard case .reminder(let target, _, _) = action.config else { return nil }
                    return target
                })
                for action in plan.actions where action.isEnabled && action.config.channel == .trigger {
                    let count = counters[action.id] ?? 0
                    let actionTotal = action.config.displayTotal
                    actionProgress.append(ActionProgress(
                        id: action.id,
                        name: action.name,
                        note: action.note,
                        count: count,
                        total: actionTotal,
                        timeWindowText: Self.windowText(action.config.window),
                        hasReminder: remindedIDs.contains(action.id),
                        firstRecordAt: recordTimes[action.id]?.first,
                        lastRecordAt: recordTimes[action.id]?.last
                    ))
                    if let actionTotal {
                        hasFinite = true
                        total += actionTotal
                        done += min(count, actionTotal)
                    } else {
                        unlimitedRecorded += count
                    }
                }
            }

            snapshot = Snapshot(
                plan: plan,
                allPlans: plans,
                actions: actionProgress,
                todayRecords: records,
                doneCount: done,
                totalCount: hasFinite ? total : nil,
                unlimitedRecorded: unlimitedRecorded,
                // 与日历共用快照判定；只看当前激活计划，避免多方案互相拉低。
                allComplete: activePlanCompletion(
                    planID: plan?.id, records: records
                )
            )
            // 灵动岛常驻卡跟随当前计划与当天进度；开关关闭时控制器会直接收卡。
            await PlanLiveActivityController.refreshFromCurrentState()
        } catch {
            toast = error.localizedDescription
        }
    }

    /// 激活计划当天是否完成，口径与日历一致（记录快照判定）。
    private func activePlanCompletion(planID: String?, records: [ExecutionRecord]) -> Bool {
        guard let planID else { return false }
        let own = records.filter { $0.planID == planID }
        return ExecutionRecord.dayCompletion(from: own) == .full
    }

    // MARK: - 触发

    /// 主按钮 / 侧边按钮共用的触发：用例只管判定与落盘，本层负责反馈与通知补齐。
    public func trigger() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try await container.triggerPlan.execute()
            switch outcome {
            case .recorded(let plan, let feedbacks, let event):
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                await container.reminderCoordinator.handle(event, plan: plan)
                // 先刷新快照，灵动岛副行读到的是本轮落盘后的真实进度。
                await reload()
                await announce(plan: plan, feedbacks: feedbacks)
                toast = nil
            case .ignored:
                // App 内按钮被刻意按下却不满足条件：只给一次轻触感，不显示笼统文字提示。
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        } catch {
            toast = error.localizedDescription
        }
    }

    /// 灵动岛反馈：取数组顺序最靠前的命中动作反馈，构造纯值 payload。
    private func announce(plan: Plan, feedbacks: [ActionFeedback]) async {
        let counters = snapshot.actions.reduce(into: [String: Int]()) { $0[$1.id] = $1.count }
        guard let payload = FeedbackPayloadBuilder.build(
            plan: plan,
            feedbacks: feedbacks,
            counters: counters,
            overwrites: FeedbackPayloadBuilder.overwrites(from: feedbacks)
        ) else { return }
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)
        await PlanLiveActivityController.sync(
            plan: plan,
            payload: payload,
            settings: LiveActivitySettingsStore.load(),
            records: snapshot.todayRecords,
            context: context
        )
    }

    // MARK: - 方案

    /// 切换当前启用方案（即时生效，不涉及草稿），随后刷新快照。
    public func activatePlan(id: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await container.managePlan.activate(id: id)
            await reload()
        } catch {
            toast = error.localizedDescription
        }
    }

    // MARK: - 清空

    public func clearRecords() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await container.clearRecords.execute()
            // 清空成功后不再弹「已清空今日记录」提示；顺手清掉可能残留的旧 toast。
            // 失败仍走下方 error 提示。
            toast = nil
            await reload()
        } catch {
            toast = error.localizedDescription
        }
    }

    // MARK: - 辅助

    private static func windowText(_ window: TimeWindow?) -> String {
        guard let window else { return String(localized: "All day") }
        return window.displayText
    }
}
