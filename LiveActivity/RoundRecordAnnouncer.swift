import ActivityKit
import Foundation
import OSLog

/// 打卡成功后在灵动岛/锁屏短暂展示反馈。
/// 设计原则：实时活动只是附加反馈，任何失败都必须静默，不能影响已落盘的打卡记录；
/// 错误写统一日志，便于真机排查而不打断用户。
public enum RoundRecordAnnouncer {
    private static let logger = Logger(subsystem: "com.richard.idid", category: "LiveActivity")
    private static let displaySeconds: UInt64 = 5

    /// 从纯值文案构造反馈并播报。两级文案由共享格式化器算好。
    public static func announce(_ payload: FeedbackPayload) {
        let attributes = FeedbackTextFormatter.attributes(from: payload)
        announce(attributes: attributes)
    }

    /// 直接播报已构造好的属性（供 Widget 与测试共用）。
    public static func announce(attributes: RoundRecordAttributes) {
        let info = ActivityAuthorizationInfo()
        guard info.areActivitiesEnabled else {
            logger.warning("实时活动未启用（系统设置中已关闭），跳过灵动岛反馈")
            return
        }

        let content = ActivityContent(
            state: RoundRecordAttributes.ContentState(),
            staleDate: nil
        )
        do {
            // 普通实时活动（非 transient）：灵动岛 compact + 锁屏都稳定显示。
            let activity = try Activity.request(
                attributes: attributes, content: content, pushType: nil
            )
            logger.info("灵动岛反馈已启动：\(attributes.capsuleTitle, privacy: .public)")

            // 短暂展示后自动结束，不常驻。
            Task {
                try? await Task.sleep(nanoseconds: displaySeconds * 1_000_000_000)
                await activity.end(content, dismissalPolicy: .immediate)
                logger.info("灵动岛反馈已自动结束")
            }
        } catch {
            logger.error("灵动岛反馈启动失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
