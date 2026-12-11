import ActivityKit
import Foundation

/// 打卡反馈实时活动的静态数据。文案在发起时由共享格式化器算好，活动生命周期内不变。
/// 主 App 与 Widget Extension 都需要此类型，因此同时编入两个 target。
public struct RoundRecordAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public init() {}
    }

    /// 胶囊标题：方案名 + 动作名（不含轮数）。
    public let capsuleTitle: String
    /// 展开态主体：动作名 + 轮数短句 / 已完成。
    public let expandedDetail: String
    /// 展开态底部副行：方案级进度快照。
    public let progressLine: String
    /// 方案内所有有上限动作是否都完成。
    public let completed: Bool

    public init(
        capsuleTitle: String,
        expandedDetail: String,
        progressLine: String,
        completed: Bool
    ) {
        self.capsuleTitle = capsuleTitle
        self.expandedDetail = expandedDetail
        self.progressLine = progressLine
        self.completed = completed
    }
}
