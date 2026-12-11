import Foundation

/// Domain 定义端口，Data 层实现；Domain 不 import UserNotifications。
public protocol NotificationScheduling: Sendable {
    /// 请求通知授权；用户拒绝时返回 false。
    @discardableResult
    func requestAuthorization() async -> Bool

    /// 排程或替换一条通知（同 identifier 覆盖）。
    func schedule(_ request: NotificationRequest) async throws

    /// 取消指定 identifier 的 pending 通知。
    func cancel(identifiers: [String]) async

    /// 当前仍 pending 的 identifier 集合。
    func pendingIdentifiers() async -> [String]
}

/// 与平台无关的通知描述。
public struct NotificationRequest: Sendable {
    public let identifier: String
    public let title: String
    public let body: String
    public let fireDate: Date
    public let sound: String?

    public init(
        identifier: String,
        title: String,
        body: String,
        fireDate: Date,
        sound: String? = nil
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.sound = sound
    }
}
