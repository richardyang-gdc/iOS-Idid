import Foundation
import UserNotifications

/// NotificationScheduling 的 UserNotifications 实现。
/// Domain 不 import UserNotifications；平台细节全部收在本类。
public final class NotificationScheduler: NotificationScheduling, @unchecked Sendable {
    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func requestAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await (try? center.requestAuthorization(options: [.alert, .sound])) ?? false
        @unknown default:
            return false
        }
    }

    public func schedule(_ request: NotificationRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = request.sound.map { UNNotificationSound(named: UNNotificationSoundName($0)) }
            ?? .default

        // 一条非重复通知：按天静默必须一天一条独立通知。
        let fireComponents = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: request.fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: fireComponents, repeats: false)
        let urRequest = UNNotificationRequest(
            identifier: request.identifier, content: content, trigger: trigger
        )
        try await center.add(urRequest)
    }

    public func cancel(identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func pendingIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(returning: requests.map(\.identifier))
            }
        }
    }
}
