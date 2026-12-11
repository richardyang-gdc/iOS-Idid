import Foundation

public protocol ClockProviding: Sendable {
    var now: Date { get }
    var calendar: Calendar { get }
}

public struct SystemClock: ClockProviding {
    public init() {}

    public var now: Date { Date() }
    public var calendar: Calendar { Calendar.current }
}
