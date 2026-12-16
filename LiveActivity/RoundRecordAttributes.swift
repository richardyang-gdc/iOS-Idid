import ActivityKit
import Foundation

/// 自定义内容在实时活动上的落点。rawValue 直接持久化。
/// 菜单只提供 top / bottom 两项；紧凑态是否显示自定义改由 customText 是否为空决定。
public enum LiveActivityCustomPosition: String, Codable, Hashable, Sendable {
    /// 展开态与锁屏卡的顶部插入自定义文字。
    case top
    /// 展开态与锁屏卡的底部插入自定义文字。
    case bottom
    /// 历史值：旧版「仅显示自定义」。已不再由菜单产生，保留仅为兼容旧存档解码。
    case compactOnly

    public static let `default`: LiveActivityCustomPosition = .top
}

/// 灵动岛显示内容开关。主 App 与 Widget Extension 都要用到，因此放在共享类型文件里。
public struct LiveActivityDisplayOptions: Codable, Hashable, Sendable {
    public var showCurrentAction: Bool
    public var showProgress: Bool
    public var showCheckInButton: Bool
    /// 用户自定义显示文案（全局一份）；空串表示不插入。
    public var customText: String
    /// 自定义文案的落点。
    public var customPosition: LiveActivityCustomPosition

    public init(
        showCurrentAction: Bool = true,
        showProgress: Bool = true,
        showCheckInButton: Bool = true,
        customText: String = "",
        customPosition: LiveActivityCustomPosition = .default
    ) {
        self.showCurrentAction = showCurrentAction
        self.showProgress = showProgress
        self.showCheckInButton = showCheckInButton
        self.customText = customText
        self.customPosition = customPosition
    }
}

/// 锁屏动作行的纯值状态：文案由主 App 算好，Widget 只负责按主页同款格式渲染。
public struct LiveActivityActionRow: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// 有效时段文案：All day 或 HH:mm–HH:mm。
    public let windowText: String
    /// 计数文案：N/total 或 N times，与主页完全一致。
    public let countText: String
    /// 首末打卡时间：仅一次打卡时无斜杠；nil = 今天还没打卡。
    public let timeText: String?
    public let isDone: Bool
    /// 展开态专用的单行文案（动作名·时段·次数·首末时间），由主 App 算好，避免 Widget 重复拼装。
    public let compactLine: String

    public init(
        id: String,
        name: String,
        windowText: String,
        countText: String,
        timeText: String?,
        isDone: Bool,
        compactLine: String = ""
    ) {
        self.id = id
        self.name = name
        self.windowText = windowText
        self.countText = countText
        self.timeText = timeText
        self.isDone = isDone
        self.compactLine = compactLine
    }
}

/// 常驻灵动岛的静态数据：计划 ID 与计划名。
/// 切换计划或改名时结束旧活动、重新启动，保证胶囊上始终是「当前计划」。
public struct RoundRecordAttributes: ActivityAttributes {
    /// 动态数据：打卡后只更新这一份状态，不重启活动。
    public struct ContentState: Codable, Hashable {
        public var actionLine: String
        public var progressLine: String
        public var completed: Bool
        public var showCurrentAction: Bool
        public var showProgress: Bool
        public var showCheckInButton: Bool
        /// 锁屏动作行：动作名 + 有效时段 + 计数 + 首末打卡时间。
        public var actionRows: [LiveActivityActionRow]
        /// 用户自定义显示文案与落点（由设置页全局配置传入）。
        public var customText: String
        public var customPosition: LiveActivityCustomPosition
        /// 展开态只显示这一行统计文案，不再显示动作明细。
        public var expandedStatsLine: String
        /// 今日任务是否全部完成，决定展开态状态图标。
        public var expandedAllDone: Bool
        /// 当前是否允许继续打卡，决定展开态是否显示打卡按钮。
        public var expandedCanCheckIn: Bool

        private enum CodingKeys: String, CodingKey {
            case actionLine, progressLine, completed, showCurrentAction, showProgress, showCheckInButton
            case actionRows, customText, customPosition
            case expandedStatsLine, expandedAllDone, expandedCanCheckIn
        }

        public static let empty = ContentState(
            actionLine: "",
            progressLine: "",
            completed: false,
            showCurrentAction: false,
            showProgress: false,
            showCheckInButton: false,
            actionRows: [],
            customText: "",
            customPosition: .default,
            expandedStatsLine: "",
            expandedAllDone: false,
            expandedCanCheckIn: false
        )

        /// 兼容 App 升级前仍在运行的 Live Activity：新增字段缺失时取安全默认值。
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            actionLine = try c.decodeIfPresent(String.self, forKey: .actionLine) ?? ""
            progressLine = try c.decodeIfPresent(String.self, forKey: .progressLine) ?? ""
            completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
            showCurrentAction = try c.decodeIfPresent(Bool.self, forKey: .showCurrentAction) ?? false
            showProgress = try c.decodeIfPresent(Bool.self, forKey: .showProgress) ?? false
            showCheckInButton = try c.decodeIfPresent(Bool.self, forKey: .showCheckInButton) ?? false
            actionRows = try c.decodeIfPresent([LiveActivityActionRow].self, forKey: .actionRows) ?? []
            customText = try c.decodeIfPresent(String.self, forKey: .customText) ?? ""
            customPosition = try c.decodeIfPresent(LiveActivityCustomPosition.self, forKey: .customPosition) ?? .default
            expandedStatsLine = try c.decodeIfPresent(String.self, forKey: .expandedStatsLine) ?? ""
            expandedAllDone = try c.decodeIfPresent(Bool.self, forKey: .expandedAllDone) ?? false
            expandedCanCheckIn = try c.decodeIfPresent(Bool.self, forKey: .expandedCanCheckIn) ?? false
        }

        public init(
            actionLine: String,
            progressLine: String,
            completed: Bool,
            showCurrentAction: Bool,
            showProgress: Bool,
            showCheckInButton: Bool,
            actionRows: [LiveActivityActionRow] = [],
            customText: String = "",
            customPosition: LiveActivityCustomPosition = .default,
            expandedStatsLine: String = "",
            expandedAllDone: Bool = false,
            expandedCanCheckIn: Bool = false
        ) {
            self.actionLine = actionLine
            self.progressLine = progressLine
            self.completed = completed
            self.showCurrentAction = showCurrentAction
            self.showProgress = showProgress
            self.showCheckInButton = showCheckInButton
            self.actionRows = actionRows
            self.customText = customText
            self.customPosition = customPosition
            self.expandedStatsLine = expandedStatsLine
            self.expandedAllDone = expandedAllDone
            self.expandedCanCheckIn = expandedCanCheckIn
        }
    }

    public let planID: String
    public let planName: String

    public init(planID: String, planName: String) {
        self.planID = planID
        self.planName = planName
    }
}
