import Foundation

/// 灵动岛文案的纯值输入。不依赖 Domain 类型，便于主 App 与 Widget 共同编译。
public struct FeedbackPayload: Sendable {
    public let planName: String
    public let actionName: String
    /// 明细短句：如「第 2 轮」「累计到 5」。已完成时可为 nil。
    public let detailText: String?
    public let completed: Bool
    /// 方案级进度：已完成数 / 总数；nil = 纯无限方案。
    public let doneCount: Int
    public let totalCount: Int?
    /// 当天无上限动作的已记录次数（纯无限方案副行用）。
    public let unlimitedRecorded: Int
    /// 今日已记录次数行；默认空以兼容旧的构造点。
    public var recordCountLine: String
    /// 存在不限次数动作时的附加说明（小字）。
    public var unlimitedHint: String
    /// 展开态统计行；默认空以兼容旧的构造点。
    public var expandedStatsLine: String
    public var expandedAllDone: Bool
    public var expandedCanCheckIn: Bool

    public init(
        planName: String,
        actionName: String,
        detailText: String?,
        completed: Bool,
        doneCount: Int,
        totalCount: Int?,
        unlimitedRecorded: Int = 0,
        recordCountLine: String = "",
        unlimitedHint: String = "",
        expandedStatsLine: String = "",
        expandedAllDone: Bool = false,
        expandedCanCheckIn: Bool = false
    ) {
        self.planName = planName
        self.actionName = actionName
        self.detailText = detailText
        self.completed = completed
        self.doneCount = doneCount
        self.totalCount = totalCount
        self.unlimitedRecorded = unlimitedRecorded
        self.recordCountLine = recordCountLine
        self.unlimitedHint = unlimitedHint
        self.expandedStatsLine = expandedStatsLine
        self.expandedAllDone = expandedAllDone
        self.expandedCanCheckIn = expandedCanCheckIn
    }
}

/// 两级文案派生，主 App 与 Widget 共用一份，杜绝两边各写导致文案漂移。
/// - 胶囊左侧固定为 App 图标 + 计划名。
/// - 展开主体显示当前动作短句；全部完成时收敛成「已完成」。
/// - 展开副行显示方案级进度快照。
public enum FeedbackTextFormatter {
    public static func capsuleTitle(_ payload: FeedbackPayload) -> String {
        if payload.completed {
            let format = NSLocalizedString(
                "%@ completed", bundle: .main, comment: "灵动岛：方案已完成"
            )
            return String(format: format, payload.planName)
        }
        return "\(payload.planName) \(payload.actionName)"
    }

    public static func expandedDetail(_ payload: FeedbackPayload) -> String {
        if payload.completed {
            return NSLocalizedString("Completed", bundle: .main, comment: "灵动岛：已完成")
        }
        if let detail = payload.detailText {
            return "\(payload.actionName) \(detail)"
        }
        return payload.actionName
    }

    public static func progressLine(_ payload: FeedbackPayload) -> String {
        if let total = payload.totalCount {
            let format = NSLocalizedString(
                "Today %lld of %lld done", bundle: .main, comment: "灵动岛副行：今日进度"
            )
            return String(format: format, payload.doneCount, total)
        }
        let format = NSLocalizedString(
            "Recorded %lld times today", bundle: .main, comment: "灵动岛副行：不限轮次"
        )
        return String(format: format, payload.unlimitedRecorded)
    }

    /// 首末打卡时间文案，主页与锁屏共用同一份规则：
    /// 只有一次打卡（首末格式化后同值）时不输出斜杠，避免 08:30/08:30。
    public static func recordTimeText(first: Date?, last: Date?) -> String? {
        guard let first else { return nil }
        let firstText = first.formatted(date: .omitted, time: .shortened)
        guard let last else { return firstText }
        let lastText = last.formatted(date: .omitted, time: .shortened)
        return firstText == lastText ? firstText : "\(firstText)/\(lastText)"
    }

    /// 把纯值 payload 转成可随时更新的 Live Activity 状态。
    public static func contentState(
        from payload: FeedbackPayload,
        options: LiveActivityDisplayOptions
    ) -> RoundRecordAttributes.ContentState {
        RoundRecordAttributes.ContentState(
            actionLine: expandedDetail(payload),
            progressLine: progressLine(payload),
            completed: payload.completed,
            showCurrentAction: options.showCurrentAction,
            showProgress: options.showProgress,
            showCheckInButton: options.showCheckInButton,
            customText: options.customText,
            customPosition: options.customPosition,
            customIcon: options.customIcon,
            recordCountLine: payload.recordCountLine,
            unlimitedHint: payload.unlimitedHint,
            expandedStatsLine: payload.expandedStatsLine,
            expandedAllDone: payload.expandedAllDone,
            expandedCanCheckIn: payload.expandedCanCheckIn
        )
    }
}
