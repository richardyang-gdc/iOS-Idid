import Foundation

/// 动作实例：基于类型创建、带用户参数的一条配置。
public struct ActionInstance: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var note: String
    /// 唯一真相源；kind / channel 由它派生。
    public var config: ActionConfig
    /// 动作级提醒文本，nil/空白 = 未定义。
    public var reminderText: String?
    /// 提醒时机基准：相对有效时段的开始后 / 结束前。
    /// 可选以兼容老数据——缺失时按 .beforeEnd（历史唯一行为）处理。
    public var reminderTiming: ReminderTiming?
    public var isEnabled: Bool
    /// 一次性动作（「不重复」）的生效日 dayKey；nil = 按星期重复（空星期=每天）。
    /// 只在 oneTimeDayKey 当天有效，跨过该日自动标记为不启用；老数据缺字段解码为 nil。
    public var oneTimeDayKey: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        note: String = "",
        config: ActionConfig = ActionConfig(),
        reminderText: String? = nil,
        reminderTiming: ReminderTiming? = nil,
        isEnabled: Bool = true,
        oneTimeDayKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.config = config
        self.reminderText = reminderText
        self.reminderTiming = reminderTiming
        self.isEnabled = isEnabled
        self.oneTimeDayKey = oneTimeDayKey
    }

    /// 解析后的提醒时机；老数据缺字段时回退「结束前」。
    public var resolvedReminderTiming: ReminderTiming {
        reminderTiming ?? .beforeEnd
    }

    /// 是否为一次性动作（「不重复」）。
    public var isOneTime: Bool { oneTimeDayKey != nil }

    /// 在指定 dayKey 当天是否有效：非一次性动作恒为 true；一次性动作仅生效日当天为 true。
    public func isEffective(on dayKey: String) -> Bool {
        guard let oneTimeDayKey else { return true }
        return oneTimeDayKey == dayKey
    }

    /// 相对指定「今天」是否已过期的一次性动作。
    public func isExpired(onDayKey todayKey: String) -> Bool {
        guard let oneTimeDayKey else { return false }
        return oneTimeDayKey < todayKey
    }

    /// 是否不应出现在历史（足印）中：
    /// 已停用，或一次性动作已过期、或记录不在其生效日。
    public func isHiddenInHistory(recordDayKey: String, todayKey: String) -> Bool {
        guard isEnabled else { return true }
        guard let oneTimeDayKey else { return false }
        return oneTimeDayKey < todayKey || oneTimeDayKey != recordDayKey
    }
}

/// 方案：若干动作实例的编排，同时只启用一个。
public struct Plan: Identifiable, Codable, Sendable {
    public let id: String
    public var name: String
    /// 方案级默认提醒文本，nil/空白 = 未定义。
    public var reminderText: String?
    /// 数组顺序 = 灵动岛取「第一个命中动作」的依据。
    public var actions: [ActionInstance]

    public init(
        id: String = UUID().uuidString,
        name: String,
        reminderText: String? = nil,
        actions: [ActionInstance] = []
    ) {
        self.id = id
        self.name = name
        self.reminderText = reminderText
        self.actions = actions
    }

    /// 一次按钮是否命中任何一个「可触发动作」。
    public var hasTriggerActions: Bool {
        actions.contains { $0.isEnabled && $0.config.channel == .trigger }
    }

    /// 方案是否「已完成」：所有启用的触发动作都达标。
    /// 有上限动作需达到上限；无限动作打一次（count ≥ 1）即算完成。
    /// - Parameter dayKey: 传入时排除该日无效的过期一次性动作。
    public func isComplete(counters: [String: Int], onDayKey dayKey: String? = nil) -> Bool {
        let triggers = actions.filter { action in
            guard action.isEnabled, action.config.channel == .trigger else { return false }
            if let dayKey { return action.isEffective(on: dayKey) }
            return true
        }
        guard !triggers.isEmpty else { return false }
        return triggers.allSatisfy { action in
            let count = counters[action.id] ?? 0
            if let target = action.config.displayTotal { return count >= target }
            return count >= 1  // 无限动作：打一次即完成
        }
    }
}

/// 打卡当时的一个动作快照：不可变，改名/改目标都不影响已记录的足印。
public struct ActionSnapshot: Codable, Sendable, Hashable {
    public let actionID: String
    public let actionName: String
    public let kindRaw: String
    /// nil = 无限动作，不参与完成度判定。
    public let displayTotal: Int?

    public init(
        actionID: String,
        actionName: String,
        kindRaw: String,
        displayTotal: Int?
    ) {
        self.actionID = actionID
        self.actionName = actionName
        self.kindRaw = kindRaw
        self.displayTotal = displayTotal
    }
}

/// 打卡当时的整份计划配置快照，是当天完成度判定的唯一依据。
public struct PlanSnapshot: Codable, Sendable, Hashable {
    public let planID: String
    public let planName: String
    public let capturedAt: Date
    /// 该计划下所有 isEnabled && channel == .trigger 的动作。
    public let actions: [ActionSnapshot]

    public init(
        planID: String,
        planName: String,
        capturedAt: Date,
        actions: [ActionSnapshot]
    ) {
        self.planID = planID
        self.planName = planName
        self.capturedAt = capturedAt
        self.actions = actions
    }

    /// 从当前计划定格一份快照。只在打卡时调用，之后不再随计划编辑变化。
    public init(plan: Plan, at date: Date) {
        self.init(
            planID: plan.id,
            planName: plan.name,
            capturedAt: date,
            actions: plan.actions.compactMap { action in
                guard action.isEnabled, action.config.channel == .trigger else { return nil }
                return ActionSnapshot(
                    actionID: action.id,
                    actionName: action.name,
                    kindRaw: action.config.kind.rawValue,
                    displayTotal: action.config.displayTotal
                )
            }
        )
    }

    /// 有上限的动作清单（保留给需要区分有限/无限的展示逻辑）。
    /// 完成度判定不再依赖此属性：无限动作打一次即完成，与有限动作一起参与判定。
    var finiteActions: [ActionSnapshot] {
        actions.filter { $0.displayTotal != nil }
    }
}

/// 某一天的完成态。none = 当天无记录；full = 所有动作达标（无限动作打一次即达标）；partial = 否则。
public enum DayCompletion: String, Sendable, Hashable {
    case none, partial, full
}

/// 一次动作执行的不可变记录；日历视图的数据源。
public struct ExecutionRecord: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let planID: String
    /// 执行时计划名快照。新记录写真实名；迁移的旧记录写固定占位。
    public let planName: String
    public let actionID: String
    /// 执行时快照，动作改名不影响历史。
    public let actionName: String
    /// 执行时快照，避免派生类型语义漂移。
    public let kindRaw: String
    public let timestamp: Date
    public let dayKey: String
    /// 计数动作本次增量；打卡为 nil。
    public let delta: Int?
    /// 打卡当日第几轮；计数为 nil。
    public let sequence: Int?
    /// 执行时备注快照，历史详情可回看。
    public let note: String
    /// 打卡当时的完整计划配置；完成度判定只依据它，不读当前计划。
    public let planSnapshot: PlanSnapshot?

    public init(
        id: String = UUID().uuidString,
        planID: String,
        planName: String,
        actionID: String,
        actionName: String,
        kind: ActionKind,
        timestamp: Date,
        dayKey: String,
        delta: Int?,
        sequence: Int?,
        note: String = "",
        planSnapshot: PlanSnapshot? = nil
    ) {
        self.id = id
        self.planID = planID
        self.planName = planName
        self.actionID = actionID
        self.actionName = actionName
        self.kindRaw = kind.rawValue
        self.timestamp = timestamp
        self.dayKey = dayKey
        self.delta = delta
        self.sequence = sequence
        self.note = note
        self.planSnapshot = planSnapshot
    }

    public var kind: ActionKind { ActionKind(rawValue: kindRaw) ?? .checkIn }

    /// 从执行记录聚合各动作当天累计值：打卡按次数，计数按 step 增量。
    public static func counters(from records: [ExecutionRecord]) -> [String: Int] {
        records.reduce(into: [:]) { result, record in
            let value = record.kind == .counter ? max(0, record.delta ?? 0) : 1
            result[record.actionID, default: 0] += value
        }
    }

    /// 统一的完成度判定：主页与日历共用，口径一致。
    /// - 目标依据记录自带的 `planSnapshot`，不读当前计划配置——历史不随编辑变化。
    /// - 同一 plan 取当天最后一条记录的快照（一天内若改过配置，以最后一次为准）。
    /// - 有上限动作需达上限；无限动作打一次（count ≥ 1）即完成。
    /// - 返回每个 planID 的完成态；无记录或无快照的 plan 不出现在结果里。
    public static func completionByPlan(from records: [ExecutionRecord]) -> [String: DayCompletion] {
        let grouped = Dictionary(grouping: records) { $0.planID }
        var result: [String: DayCompletion] = [:]
        for (planID, dayRecords) in grouped {
            guard let snapshot = dayRecords.compactMap(\.planSnapshot).last else { continue }
            // 快照的 actions 已只含启用且 channel==.trigger 的动作。
            guard !snapshot.actions.isEmpty else {
                result[planID] = .partial
                continue
            }
            let counters = counters(from: dayRecords)
            let done = snapshot.actions.allSatisfy { action in
                let count = counters[action.actionID] ?? 0
                if let target = action.displayTotal { return count >= target }
                return count >= 1  // 无限动作：打一次即完成
            }
            result[planID] = done ? .full : .partial
        }
        return result
    }

    /// 某天整体完成态：涉及的 plan 全部 full 才 full；有任一 partial 则 partial；无记录 none。
    public static func dayCompletion(from records: [ExecutionRecord]) -> DayCompletion {
        let byPlan = completionByPlan(from: records)
        if byPlan.isEmpty { return .none }
        return byPlan.values.allSatisfy { $0 == .full } ? .full : .partial
    }

    /// 足印历史过滤：剔除当前已停用或已过期动作的记录，并同步从记录快照里去掉这些动作，
    /// 避免历史完成度被已隐藏的动作拖成「部分完成」。
    /// 已删除方案 / 已删除动作的历史记录保持原样（仍按历史事实展示）。
    public static func visibleInHistory(
        _ records: [ExecutionRecord],
        plans: [Plan],
        todayKey: String
    ) -> [ExecutionRecord] {
        let plansByID = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0) })
        return records.compactMap { record in
            guard let plan = plansByID[record.planID] else { return record }
            let actionsByID = Dictionary(uniqueKeysWithValues: plan.actions.map { ($0.id, $0) })
            if let action = actionsByID[record.actionID],
               action.isHiddenInHistory(recordDayKey: record.dayKey, todayKey: todayKey) {
                return nil
            }
            guard let snapshot = record.planSnapshot else { return record }
            let visibleIDs = Set(snapshot.actions.map(\.actionID).filter { id in
                guard let action = actionsByID[id] else { return true }
                return !action.isHiddenInHistory(recordDayKey: record.dayKey, todayKey: todayKey)
            })
            guard visibleIDs.count != snapshot.actions.count else { return record }
            let filteredSnapshot = PlanSnapshot(
                planID: snapshot.planID,
                planName: snapshot.planName,
                capturedAt: snapshot.capturedAt,
                actions: snapshot.actions.filter { visibleIDs.contains($0.actionID) }
            )
            return ExecutionRecord(
                id: record.id,
                planID: record.planID,
                planName: record.planName,
                actionID: record.actionID,
                actionName: record.actionName,
                kind: record.kind,
                timestamp: record.timestamp,
                dayKey: record.dayKey,
                delta: record.delta,
                sequence: record.sequence,
                note: record.note,
                planSnapshot: filteredSnapshot
            )
        }
    }
}

/// 当天累计，可由当天 ExecutionRecord 聚合派生，单独缓存仅为性能。
public struct ActionRuntime: Codable, Sendable {
    public var actionID: String
    /// 当前累计所属日；与今天不符即视为 0。
    public var dayKey: String
    public var counter: Int

    public init(actionID: String, dayKey: String, counter: Int = 0) {
        self.actionID = actionID
        self.dayKey = dayKey
        self.counter = counter
    }
}
