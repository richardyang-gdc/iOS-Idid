import Foundation

/// 动作实例：基于类型创建、带用户参数的一条配置。
public struct ActionInstance: Identifiable, Codable, Sendable {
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

    public init(
        id: String = UUID().uuidString,
        name: String,
        note: String = "",
        config: ActionConfig = ActionConfig(),
        reminderText: String? = nil,
        reminderTiming: ReminderTiming? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.config = config
        self.reminderText = reminderText
        self.reminderTiming = reminderTiming
        self.isEnabled = isEnabled
    }

    /// 解析后的提醒时机；老数据缺字段时回退「结束前」。
    public var resolvedReminderTiming: ReminderTiming {
        reminderTiming ?? .beforeEnd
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

    /// 方案是否「已完成」：至少一个有上限动作，且全部有上限动作都达上限。
    /// 纯无限方案不判完成（评审 U8）。
    public func isComplete(counters: [String: Int]) -> Bool {
        let finite = actions.filter {
            $0.isEnabled && $0.config.channel == .trigger && $0.config.displayTotal != nil
        }
        guard !finite.isEmpty else { return false }
        return finite.allSatisfy { action in
            let target = action.config.displayTotal ?? 0
            return (counters[action.id] ?? 0) >= target
        }
    }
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
        note: String = ""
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
    }

    public var kind: ActionKind { ActionKind(rawValue: kindRaw) ?? .checkIn }

    /// 从执行记录聚合各动作当天累计值：打卡按次数，计数按 step 增量。
    public static func counters(from records: [ExecutionRecord]) -> [String: Int] {
        records.reduce(into: [:]) { result, record in
            let value = record.kind == .counter ? max(0, record.delta ?? 0) : 1
            result[record.actionID, default: 0] += value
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
