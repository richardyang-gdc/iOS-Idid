import Foundation

/// 灵动岛两级文案的纯值输入。不依赖 Domain 类型，便于主 App 与 Widget 共同编译。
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

    public init(
        planName: String,
        actionName: String,
        detailText: String?,
        completed: Bool,
        doneCount: Int,
        totalCount: Int?,
        unlimitedRecorded: Int = 0
    ) {
        self.planName = planName
        self.actionName = actionName
        self.detailText = detailText
        self.completed = completed
        self.doneCount = doneCount
        self.totalCount = totalCount
        self.unlimitedRecorded = unlimitedRecorded
    }
}

/// 两级文案派生，主 App 与 Widget 共用一份，杜绝两边各写导致文案漂移（评审 F1）。
/// - 胶囊：方案名 + 动作名；全部完成时是「方案名 已完成」，均不含轮数。
/// - 展开主体：动作名 + 明细短句；全部完成是「已完成」。
/// - 展开副行：方案级进度快照。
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

    public static func attributes(from payload: FeedbackPayload) -> RoundRecordAttributes {
        RoundRecordAttributes(
            capsuleTitle: capsuleTitle(payload),
            expandedDetail: expandedDetail(payload),
            progressLine: progressLine(payload),
            completed: payload.completed
        )
    }
}
