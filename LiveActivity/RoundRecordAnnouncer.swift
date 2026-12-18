import ActivityKit
import Foundation
import OSLog

/// 灵动岛常驻设置。总开关关闭时不启动任何实时活动；显示内容开关只影响卡片上的信息行。
public struct LiveActivitySettings: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var showCurrentAction: Bool
    public var showProgress: Bool
    public var showCheckInButton: Bool
    /// 用户自定义显示文案（全局一份）。
    public var customText: String
    public var customPosition: LiveActivityCustomPosition
    /// 紧凑态自定义文案前的小图标。
    public var customIcon: LiveActivityCustomIcon

    public init(
        isEnabled: Bool = false,
        showCurrentAction: Bool = true,
        showProgress: Bool = true,
        showCheckInButton: Bool = true,
        customText: String = "",
        customPosition: LiveActivityCustomPosition = .default,
        customIcon: LiveActivityCustomIcon = .default
    ) {
        self.isEnabled = isEnabled
        self.showCurrentAction = showCurrentAction
        self.showProgress = showProgress
        self.showCheckInButton = showCheckInButton
        self.customText = customText
        self.customPosition = customPosition
        self.customIcon = customIcon
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, showCurrentAction, showProgress, showCheckInButton, customText, customPosition, customIcon
    }

    /// 兼容加字段前的旧存档：缺 key 时用默认值，不丢已有的开关状态。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        showCurrentAction = try c.decodeIfPresent(Bool.self, forKey: .showCurrentAction) ?? true
        showProgress = try c.decodeIfPresent(Bool.self, forKey: .showProgress) ?? true
        showCheckInButton = try c.decodeIfPresent(Bool.self, forKey: .showCheckInButton) ?? true
        customText = try c.decodeIfPresent(String.self, forKey: .customText) ?? ""
        let decodedPosition = try c.decodeIfPresent(LiveActivityCustomPosition.self, forKey: .customPosition) ?? .default
        // 旧版 compactOnly 已无菜单入口，升级后归一为默认落点，避免语义残留。
        customPosition = decodedPosition == .compactOnly ? .default : decodedPosition
        customIcon = try c.decodeIfPresent(LiveActivityCustomIcon.self, forKey: .customIcon) ?? .default
    }

    /// 显示开关已收归为单一总开关：只需控制是否常驻，卡片内容一律完整展示。
    /// 保留字段以兼容历史存档解码，但不再按字段隐藏信息行；自定义文案与落点照常透传。
    public var displayOptions: LiveActivityDisplayOptions {
        LiveActivityDisplayOptions(
            showCurrentAction: true,
            showProgress: true,
            showCheckInButton: true,
            customText: customText,
            customPosition: customPosition,
            customIcon: customIcon
        )
    }
}

/// 全局设置的本地持久化。只在主 App 使用，Widget 通过 ContentState 拿到显示开关结果。
public enum LiveActivitySettingsStore {
    private static let key = "idid.liveActivity.settings.v1"
    private static let defaults = UserDefaults.standard
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public static func load() -> LiveActivitySettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? decoder.decode(LiveActivitySettings.self, from: data)
        else { return LiveActivitySettings() }
        return settings
    }

    public static func save(_ settings: LiveActivitySettings) {
        guard let data = try? encoder.encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// 常驻灵动岛的唯一入口：App 前台、设置变更、后台打卡都走这里。
/// 同一计划只维持一张卡，打卡只做 update；计划切换/改名才结束旧卡重新启动。
public enum PlanLiveActivityController {
    private static let logger = Logger(subsystem: "com.richard.idid", category: "LiveActivity")

    /// 串行闸门：启动 / 更新 / 结束三类操作全部排队执行。
    /// 设置开关快速关-开、打卡与前台刷新并发时，若不排队，先发出的 endAll 可能在
    /// 后发出的 request 之后才落到系统，把刚启动的活动关掉——表现为「开关打开但灵动岛不显示」。
    private actor SerialGate {
        private var tail: Task<Void, Never>?

        func run(_ operation: @escaping () async -> Void) async {
            let previous = tail
            let task = Task {
                await previous?.value
                await operation()
            }
            tail = task
            await task.value
        }
    }

    private static let gate = SerialGate()

    /// 从当前落盘数据重建卡片状态。用于 App 进入前台、设置页变更、计划切换后。
    public static func refreshFromCurrentState() async {
        await gate.run { await refreshFromCurrentStateLocked() }
    }

    private static func refreshFromCurrentStateLocked() async {
        let settings = LiveActivitySettingsStore.load()
        guard settings.isEnabled else {
            await endAllLocked()
            return
        }

        let container = AppContainer.shared
        let plans = (try? await container.planRepo.loadAll()) ?? []
        let activeID = try? await container.activeStore.loadID()
        guard let plan = plans.first(where: { $0.id == activeID }) ?? plans.first else {
            await endAllLocked()
            return
        }

        let context = TriggerContext(now: Date(), calendar: .current)
        let records = (try? await container.recordRepo.records(on: context.dayKey)) ?? []
        let counters = ExecutionRecord.counters(from: records)
        let completed = ExecutionRecord.dayCompletion(
            from: records.filter { $0.planID == plan.id }
        ) == .full

        let firstPending = plan.actions.first { action in
            guard action.isEnabled, action.config.channel == .trigger,
                  action.isEffective(on: context.dayKey) else { return false }
            if let total = action.config.displayTotal { return (counters[action.id] ?? 0) < total }
            return true
        }

        var done = 0
        var total = 0
        var hasFinite = false
        var unlimited = 0
        for action in plan.actions where action.isEnabled
            && action.config.channel == .trigger
            && action.isEffective(on: context.dayKey) {
            if let limit = action.config.displayTotal {
                hasFinite = true
                total += limit
                done += min(counters[action.id] ?? 0, limit)
            } else {
                unlimited += counters[action.id] ?? 0
            }
        }

        let payload = FeedbackPayload(
            planName: plan.name,
            actionName: firstPending?.name ?? "",
            detailText: nil,
            completed: completed,
            doneCount: done,
            totalCount: hasFinite ? total : nil,
            unlimitedRecorded: unlimited
        )
        await syncLocked(plan: plan, payload: payload, settings: settings, records: records, context: context)
    }

    /// 打卡后精确更新：payload 带本轮短句，卡片不重启、不闪烁。
    public static func sync(
        plan: Plan,
        payload: FeedbackPayload,
        settings: LiveActivitySettings,
        records: [ExecutionRecord],
        context: TriggerContext
    ) async {
        await gate.run {
            await syncLocked(
                plan: plan, payload: payload, settings: settings, records: records, context: context
            )
        }
    }

    private static func syncLocked(
        plan: Plan,
        payload: FeedbackPayload,
        settings: LiveActivitySettings,
        records: [ExecutionRecord],
        context: TriggerContext
    ) async {
        guard settings.isEnabled else {
            await endAllLocked()
            return
        }

        var payload = payload
        let summary = FeedbackPayloadBuilder.expandedSummary(
            plan: plan,
            records: records,
            context: context
        )
        payload.expandedStatsLine = summary.statsLine
        payload.expandedAllDone = summary.allDone
        payload.expandedCanCheckIn = summary.canCheckIn
        payload.recordCountLine = summary.recordCountLine
        payload.unlimitedHint = summary.unlimitedHint
        let attributes = RoundRecordAttributes(planID: plan.id, planName: plan.name)
        let state = FeedbackTextFormatter.contentState(from: payload, options: settings.displayOptions)
        let content = ActivityContent(state: state, staleDate: nil)
        let existing = Activity<RoundRecordAttributes>.activities

        // 只认仍处于活跃态的同一张卡：系统约 8 小时会自动结束实时活动，
        // 已结束（ended/dismissed）的活动可能残留在 activities 列表里。
        // 若把它当作可更新对象，会一直走 update 而永远不重新 request，
        // 表现为「灵动岛退出后关闭再开启也无效」。
        if let same = existing.first(where: {
            $0.activityState == .active
                && $0.attributes.planID == plan.id
                && $0.attributes.planName == plan.name
        }) {
            await same.update(content)
            return
        }

        await endAllLocked()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            logger.error("系统未开启本 App 的实时活动权限，无法启动灵动岛")
            return
        }
        do {
            _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
            logger.info("常驻灵动岛已启动：\(plan.name, privacy: .public)")
        } catch {
            logger.error("常驻灵动岛启动失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 关闭开关、无计划、切换计划时收掉所有本 App 的实时活动。
    public static func endAll() async {
        await gate.run { await endAllLocked() }
    }

    private static func endAllLocked() async {
        let content = ActivityContent(state: RoundRecordAttributes.ContentState.empty, staleDate: nil)
        for activity in Activity<RoundRecordAttributes>.activities {
            switch activity.activityState {
            case .active, .stale, .pending:
                await activity.end(content, dismissalPolicy: .immediate)
            case .ended, .dismissed:
                // 已经结束的活动无需再次 end，系统会自行清理。
                break
            @unknown default:
                break
            }
        }
    }
}
