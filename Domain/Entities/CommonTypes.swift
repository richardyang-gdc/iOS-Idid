import Foundation

/// 星期，rawValue 对齐 Calendar.component(.weekday)：周日 = 1 ... 周六 = 7。
public enum Weekday: Int, Codable, Hashable, Sendable, CaseIterable {
    case sunday = 1
    case monday = 2
    case tuesday = 3
    case wednesday = 4
    case thursday = 5
    case friday = 6
    case saturday = 7

    /// 界面展示顺序：周一到周日。
    public static let displayOrder: [Weekday] = [
        .monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday
    ]

    private static let symbols = WeekdaySymbols()

    /// 短标签取系统符号表，新增语言无需改代码。
    public var shortLabel: String { Self.symbols.short[rawValue - 1] }
    public var fullLabel: String { Self.symbols.full[rawValue - 1] }

    public init?(calendar: Calendar, date: Date) {
        self.init(rawValue: calendar.component(.weekday, from: date))
    }
}

private struct WeekdaySymbols {
    let short: [String]
    let full: [String]

    init() {
        let formatter = DateFormatter()
        short = Self.normalized(formatter.shortStandaloneWeekdaySymbols ?? [])
        full = Self.normalized(formatter.weekdaySymbols ?? [])
    }

    private static func normalized(_ symbols: [String]) -> [String] {
        guard symbols.count == 7 else {
            return (0..<7).map { $0 < symbols.count ? symbols[$0] : "" }
        }
        return symbols
    }
}

/// 每日有效时段，以「当天 0 点起的分钟数」表示；支持跨午夜。
public struct TimeWindow: Codable, Hashable, Sendable {
    public let startMinutes: Int
    public let endMinutes: Int

    public init(startMinutes: Int, endMinutes: Int) {
        self.startMinutes = max(0, min(1439, startMinutes))
        self.endMinutes = max(0, min(1439, endMinutes))
    }

    public init?(startHour: Int, startMinute: Int, endHour: Int, endMinute: Int) {
        guard (0...23).contains(startHour), (0...23).contains(endHour),
              (0...59).contains(startMinute), (0...59).contains(endMinute) else {
            return nil
        }
        self.init(
            startMinutes: startHour * 60 + startMinute,
            endMinutes: endHour * 60 + endMinute
        )
    }

    /// 展示用文本：HH:mm–HH:mm（24 小时制）。主页与编辑页共用，
    /// 避免两处各自格式化导致格式不一致（曾出现主页直接显示分钟数 390–485）。
    public var displayText: String {
        String(
            format: "%02d:%02d–%02d:%02d",
            startMinutes / 60, startMinutes % 60,
            endMinutes / 60, endMinutes % 60
        )
    }

    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = components.hour, let minute = components.minute else { return false }
        let minutes = hour * 60 + minute
        if startMinutes <= endMinutes {
            return minutes >= startMinutes && minutes <= endMinutes
        }
        return minutes >= startMinutes || minutes <= endMinutes
    }

    /// 窗口结束时刻（当天）。供提醒计算「结束前 N 分钟」。
    public func endDate(on date: Date, calendar: Calendar) -> Date? {
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = endMinutes / 60
        components.minute = endMinutes % 60
        components.second = 0
        return calendar.date(from: components)
    }

    /// 窗口开始时刻（当天）。供提醒计算「开始后 N 分钟」。
    public func startDate(on date: Date, calendar: Calendar) -> Date? {
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = startMinutes / 60
        components.minute = startMinutes % 60
        components.second = 0
        return calendar.date(from: components)
    }
}

public extension Date {
    /// 用户日历下的日键，按日历日归零与历史查询都用它。
    func dayKey(calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: self)
        return String(format: "%04d-%02d-%02d",
                      components.year ?? 0,
                      components.month ?? 0,
                      components.day ?? 0)
    }
}

public extension Notification.Name {
    /// 方案配置、运行态或记录落盘后广播，界面据此刷新。
    static let planDidChange = Notification.Name("idid.plan.didChange")
}
