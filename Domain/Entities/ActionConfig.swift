import Foundation

/// 唯一的动作类型真相源。新增动作 = 加一个 case + 关联配置。
public enum ActionConfig: Codable, Equatable, Sendable {
    case checkIn(
        targetRounds: Int?, window: TimeWindow?, weekdays: Set<Weekday>
    )
    case counter(
        step: Int, targetValue: Int?, window: TimeWindow?, weekdays: Set<Weekday>
    )
    case reminder(
        targetActionID: String, leadMinutes: Int, sound: String?
    )

    public init() {
        self = .checkIn(targetRounds: nil, window: nil, weekdays: [])
    }
}

/// 派生的类型标识：仅供展示、注册表 key、本地化分类，不单独存储。
public enum ActionKind: String, Codable, Sendable, CaseIterable {
    case checkIn, counter, reminder
}

/// 提醒相对被监视动作有效时段的时机基准。
/// 单独作为 ActionInstance 的可选字段存储（见 reminderTiming），
/// 老数据缺字段时按 .beforeEnd 处理，无需数据迁移。
public enum ReminderTiming: String, Codable, Equatable, Sendable, CaseIterable {
    case afterStart   // 开始后 N 分钟
    case beforeEnd    // 结束前 N 分钟（历史默认）
}

public enum ActionChannel: String, Codable, Sendable {
    /// 打卡、计数：按按钮时判定并执行。
    case trigger
    /// 提醒：只在保存/完成时排程或取消，永不出现在按钮链路。
    case schedule
}

public extension ActionConfig {
    var kind: ActionKind {
        switch self {
        case .checkIn: return .checkIn
        case .counter: return .counter
        case .reminder: return .reminder
        }
    }

    var channel: ActionChannel {
        switch self {
        case .checkIn, .counter: return .trigger
        case .reminder: return .schedule
        }
    }

    /// 是否还能执行。打卡/计数按上限判定；提醒恒为 false（不参与按钮链路）。
    func isExhausted(counter: Int) -> Bool {
        switch self {
        case .checkIn(let target, _, _):
            return target.map { counter >= $0 } ?? false
        case .counter(_, let target, _, _):
            return target.map { counter >= $0 } ?? false
        case .reminder:
            return false
        }
    }

    /// UI 派生的显示上限；nil = 不限，进度卡显示「已记 N 次」而非 "N / ∞"。
    var displayTotal: Int? {
        switch self {
        case .checkIn(let target, _, _): return target
        case .counter(_, let target, _, _): return target
        case .reminder: return nil
        }
    }

    /// 触发类动作的有效时段；提醒无自己的时段，跟随被监视动作。
    var window: TimeWindow? {
        switch self {
        case .checkIn(_, let window, _): return window
        case .counter(_, _, let window, _): return window
        case .reminder: return nil
        }
    }

    /// 触发类动作的重复星期；提醒跟随被监视动作。
    var weekdays: Set<Weekday> {
        switch self {
        case .checkIn(_, _, let weekdays): return weekdays
        case .counter(_, _, _, let weekdays): return weekdays
        case .reminder: return []
        }
    }

    /// 计数动作每次的增量；打卡恒为 1。
    var step: Int {
        switch self {
        case .checkIn: return 1
        case .counter(let step, _, _, _): return step
        case .reminder: return 0
        }
    }
}

/// 领域层只返回结构化的"发生了什么"，不含本地化文案。
public enum ActionDetail: Sendable {
    case checkIn(round: Int, completed: Bool)
    case counter(value: Int, completed: Bool)
}

public struct ActionFeedback: Sendable {
    /// 触发动作的稳定 ID，供呈现层精确覆盖计数；执行器自身返回空串。
    public let actionID: String
    public let actionName: String
    public let kind: ActionKind
    public let detail: ActionDetail

    public init(
        actionID: String = "",
        actionName: String,
        kind: ActionKind,
        detail: ActionDetail
    ) {
        self.actionID = actionID
        self.actionName = actionName
        self.kind = kind
        self.detail = detail
    }
}
