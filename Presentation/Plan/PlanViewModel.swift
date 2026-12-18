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
        /// 当天已记过感受的动作键（"planID|actionID"），驱动动作行感受图标空心/实心。
        public let recordedFeelingKeys: Set<String>
        /// 当天是否已记录「当日感受」，驱动计划名行右侧感受图标空心/实心（与足印页同源）。
        public let hasDayFeeling: Bool

        public static let empty = Snapshot(
            plan: nil, allPlans: [], actions: [], todayRecords: [],
            doneCount: 0, totalCount: nil, unlimitedRecorded: 0, allComplete: false,
            recordedFeelingKeys: [], hasDayFeeling: false
        )
    }

    @Published public private(set) var snapshot: Snapshot = .empty
    @Published public private(set) var toast: String?
    @Published public private(set) var isBusy = false

    /// 轻提示自动消失的定时任务；每次弹新提示先取消旧的，避免旧任务误清新提示。
    private var toastDismissTask: Task<Void, Never>?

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
            async let dayRecords = container.recordRepo.records(on: context.dayKey)
            async let feelingKeys = container.feelingRepo.actionFeelingKeys(on: context.dayKey)
            // 当日感受按计划隔离：只读当前启用计划这一条，切换计划后图标状态才跟着切换。
            var planDayFeeling: DailyFeeling?
            if let plan {
                planDayFeeling = try? await container.feelingRepo.feeling(
                    on: context.dayKey, planID: plan.id
                )
            }
            let records = try await dayRecords
            let recordedFeelingKeys = try await feelingKeys
            let hasDayFeeling = planDayFeeling != nil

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
                for action in plan.actions where action.isEnabled
                    && action.config.channel == .trigger
                    && action.isEffective(on: context.dayKey) {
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
                ),
                recordedFeelingKeys: recordedFeelingKeys,
                hasDayFeeling: hasDayFeeling
            )
            // 灵动岛常驻卡跟随当前计划与当天进度；开关关闭时控制器会直接收卡。
            await PlanLiveActivityController.refreshFromCurrentState()
        } catch {
            showToast(error.localizedDescription)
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
            case .ignored:
                // App 内按钮被刻意按下却不满足条件：只给一次轻触感，不显示笼统文字提示。
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    /// 单动作打卡：只给指定动作记一次，不轮循其它动作。
    /// 成功提示「已记录」，已完成/不在有效时段分别给 toast，防连点则静默。
    public func recordAction(id actionID: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try await container.recordAction.execute(actionID: actionID)
            switch outcome {
            case .recorded(let plan, let feedback, let event):
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                await container.reminderCoordinator.handle(event, plan: plan)
                // 先刷新快照再推灵动岛，副行读到的是本轮落盘后的真实进度。
                await reload()
                await announce(plan: plan, feedbacks: [feedback])
                showToast(NSLocalizedString("Recorded", comment: "单动作打卡成功提示"))
            case .rejected(let reason):
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                switch reason {
                case .alreadyDone:
                    showToast(NSLocalizedString(
                        "Completed. Long press to clear today's check-in record.",
                        comment: "单动作打卡：已完成（提示可长按清除）"
                    ))
                case .outsideWindow:
                    showToast(NSLocalizedString(
                        "Not within the valid time window",
                        comment: "单动作打卡：不在有效时段"
                    ))
                }
            case .ignored:
                // 防连点或动作失效：与全局触发一致，只给轻触觉、不显示文字。
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    /// 长按手戳：绕过有效时段强制完成该动作，补足剩余次数；
    /// 成功提示「已标记为完成」，次数与首末时间由正常记录派生，口径不变。
    public func forceRecordAction(id actionID: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try await container.recordAction.execute(actionID: actionID, forced: true)
            switch outcome {
            case .recorded(let plan, let feedback, let event):
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                await container.reminderCoordinator.handle(event, plan: plan)
                await reload()
                await announce(plan: plan, feedbacks: [feedback])
                showToast(NSLocalizedString("Marked as completed", comment: "长按手戳强制打卡成功提示"))
            case .rejected(let reason):
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                switch reason {
                case .alreadyDone:
                    showToast(NSLocalizedString(
                        "Completed. Long press to clear today's check-in record.",
                        comment: "单动作打卡：已完成（提示可长按清除）"
                    ))
                case .outsideWindow:
                    showToast(NSLocalizedString("Not within the valid time window", comment: "单动作打卡：不在有效时段"))
                }
            case .ignored:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    /// 灵动岛反馈：取数组顺序最靠前的命中动作反馈，构造纯值 payload。
    private func announce(plan: Plan, feedbacks: [ActionFeedback]) async {
        let counters = snapshot.actions.reduce(into: [String: Int]()) { $0[$1.id] = $1.count }
        let context = TriggerContext(now: clock.now, calendar: clock.calendar)
        guard let payload = FeedbackPayloadBuilder.build(
            plan: plan,
            feedbacks: feedbacks,
            counters: counters,
            overwrites: FeedbackPayloadBuilder.overwrites(from: feedbacks),
            dayKey: context.dayKey
        ) else { return }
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
            showToast(error.localizedDescription)
        }
    }

    // MARK: - 清空

    /// 清除单个动作当天的全部打卡记录（长按已完成动作并确认后调用）；
    /// 静默刷新次数/首末时间/完成度/灵动岛，不弹 toast。
    public func clearActionRecords(id actionID: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await container.clearRecords.execute(actionID: actionID)
            await reload()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func clearRecords() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await container.clearRecords.execute()
            await reload()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    // MARK: - 轻提示

    /// 统一 toast 入口：弹文案后 2 秒自动消失。
    /// 每次调用先取消上一次的清除任务——否则连续弹两次时，旧任务会在第一个 2 秒到点后
    /// 把第二条提示提前擦掉（原代码每条提示永不消失，不存在这个竞态，封装后必须处理）。
    public func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toast = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            // 双重校验：任务没被取消，且要清的还是自己弹的那条，避免误清新提示。
            guard !Task.isCancelled, let self = self, self.toast == message else { return }
            self.toast = nil
            self.toastDismissTask = nil
        }
    }

    // MARK: - 辅助

    private static func windowText(_ window: TimeWindow?) -> String {
        guard let window else { return String(localized: "All day") }
        return window.displayText
    }
}
