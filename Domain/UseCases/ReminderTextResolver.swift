import Foundation

/// 提醒文本覆盖链：提醒自身 > 被监视动作 > 方案级 > 默认（方案名 + 动作名）。
/// 提醒内嵌到动作后，每个提醒可单独写文本；保留动作级以兼容既有配置。
public enum ReminderTextResolver {
    public static func resolve(
        plan: Plan,
        monitored: ActionInstance?,
        reminder: ActionInstance? = nil
    ) -> String {
        for text in [reminder?.reminderText, monitored?.reminderText, plan.reminderText] {
            if let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return "\(plan.name) · \(monitored?.name ?? "")"
    }
}
