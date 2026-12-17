import ActivityKit
import Foundation

/// 自定义内容在实时活动上的落点。rawValue 直接持久化。
/// 菜单提供 顶部 / 底部 / 停用 三项；停用表示所有形态都不插入自定义文案。
public enum LiveActivityCustomPosition: String, Codable, Hashable, Sendable {
    /// 展开态与锁屏卡的顶部插入自定义文字。
    case top
    /// 展开态与锁屏卡的底部插入自定义文字。
    case bottom
    /// 停用：任何形态都不显示自定义文案，回退到系统默认内容。
    case disabled
    /// 历史值：旧版「仅显示自定义」。已不再由菜单产生，保留仅为兼容旧存档解码。
    case compactOnly

    public static let `default`: LiveActivityCustomPosition = .top
}

/// 紧凑态自定义文案前的小图标，由设置页选择；颜色统一用系统强调色。
public enum LiveActivityCustomIcon: String, Codable, Hashable, Sendable {
    case reminder
    case important
    case attention

    public static let `default`: LiveActivityCustomIcon = .reminder

    /// 系统原生 SF Symbol 名，Widget 直接用 Image(systemName:) 渲染。
    public var symbolName: String {
        switch self {
        case .reminder: return "bell.fill"
        case .important: return "exclamationmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        }
    }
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
    /// 紧凑态自定义文案前的小图标。
    public var customIcon: LiveActivityCustomIcon

    public init(
        showCurrentAction: Bool = true,
        showProgress: Bool = true,
        showCheckInButton: Bool = true,
        customText: String = "",
        customPosition: LiveActivityCustomPosition = .default,
        customIcon: LiveActivityCustomIcon = .default
    ) {
        self.showCurrentAction = showCurrentAction
        self.showProgress = showProgress
        self.showCheckInButton = showCheckInButton
        self.customText = customText
        self.customPosition = customPosition
        self.customIcon = customIcon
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
        /// 用户自定义显示文案与落点（由设置页全局配置传入）。
        public var customText: String
        public var customPosition: LiveActivityCustomPosition
        /// 紧凑态自定义文案前的小图标。
        public var customIcon: LiveActivityCustomIcon
        /// 展开态与锁屏卡共用：今日已记录次数行（打卡后次数变化）。
        public var recordCountLine: String
        /// 存在不限次数动作时的附加说明（小字）。
        public var unlimitedHint: String
        /// 展开态只显示这一行统计文案，不再显示动作明细。
        public var expandedStatsLine: String
        /// 今日任务是否全部完成，决定展开态状态图标。
        public var expandedAllDone: Bool
        /// 当前是否允许继续打卡，决定展开态是否显示打卡按钮。
        public var expandedCanCheckIn: Bool

        private enum CodingKeys: String, CodingKey {
            case actionLine, progressLine, completed, showCurrentAction, showProgress, showCheckInButton
            case customText, customPosition, customIcon
            case recordCountLine, unlimitedHint
            case expandedStatsLine, expandedAllDone, expandedCanCheckIn
        }

        public static let empty = ContentState(
            actionLine: "",
            progressLine: "",
            completed: false,
            showCurrentAction: false,
            showProgress: false,
            showCheckInButton: false,
            customText: "",
            customPosition: .default,
            customIcon: .default,
            recordCountLine: "",
            unlimitedHint: "",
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
            customText = try c.decodeIfPresent(String.self, forKey: .customText) ?? ""
            customPosition = try c.decodeIfPresent(LiveActivityCustomPosition.self, forKey: .customPosition) ?? .default
            customIcon = try c.decodeIfPresent(LiveActivityCustomIcon.self, forKey: .customIcon) ?? .default
            recordCountLine = try c.decodeIfPresent(String.self, forKey: .recordCountLine) ?? ""
            unlimitedHint = try c.decodeIfPresent(String.self, forKey: .unlimitedHint) ?? ""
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
            customText: String = "",
            customPosition: LiveActivityCustomPosition = .default,
            customIcon: LiveActivityCustomIcon = .default,
            recordCountLine: String = "",
            unlimitedHint: String = "",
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
            self.customText = customText
            self.customPosition = customPosition
            self.customIcon = customIcon
            self.recordCountLine = recordCountLine
            self.unlimitedHint = unlimitedHint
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
