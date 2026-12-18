import Foundation

/// 感受照片附件引用：只存文件 id 与创建时间，图片文件由 FeelingPhotoStore 管理。
/// 图片落盘即压缩、摆正方向并去除 EXIF 元数据，数据库不存 blob。
public struct FeelingPhoto: Codable, Sendable, Hashable, Identifiable {
    /// 单条感受最多可附加的照片数量。
    public static let maxCount = 9

    public let id: String
    public let createdAt: Date

    public init(id: String = UUID().uuidString, createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
    }
}

/// 某计划某天的「当日感受」。联合唯一键 dayKey + planID：一个计划一天最多一份。
/// planName 为记录时的计划名快照，改名/删除计划不丢历史；createdAt / updatedAt 双时间戳
/// 与动作感受同口径，供影片生成按计划聚合时间轴与情绪曲线。
/// moodValue 是唯一真相源（0...1 连续值）；档位文案与颜色都从它派生，不单独存库。
public struct DailyFeeling: Codable, Sendable, Hashable {
    /// 「当下感受」文本上限，按用户可见字符（Character）计：中文一字、emoji 一个都算 1。
    public static let maxTextLength = 200

    public let dayKey: String
    public let planID: String
    /// 记录时的计划名快照，改名不丢历史；影片生成可直接取用当时的名字。
    public let planName: String
    public var moodValue: Double
    public var text: String
    /// 照片附件引用（按添加顺序），文件由 FeelingPhotoStore 管理。
    public var photos: [FeelingPhoto]
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        dayKey: String,
        planID: String = "",
        planName: String = "",
        moodValue: Double,
        text: String = "",
        photos: [FeelingPhoto] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.dayKey = dayKey
        self.planID = planID
        self.planName = planName
        self.moodValue = min(1, max(0, moodValue))
        self.text = Self.truncatedText(text)
        self.photos = Array(photos.prefix(FeelingPhoto.maxCount))
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 粘贴或程序写入时统一截断，避免 UI 与仓库层规则不一致。
    public static func truncatedText(_ text: String) -> String {
        String(text.prefix(maxTextLength))
    }
}

/// 某个动作在某一天的「当下感受」：联合唯一键 dayKey + planID + actionID，每个动作每天一份、可反复编辑覆盖。
/// 与 DailyFeeling（计划级当日感受，dayKey + planID 唯一键）并存、互不干扰。
/// 快照名让改名不丢历史；连续 moodValue + 双时间戳为将来影片生成保留时间轴与情绪曲线数据。
public struct ActionFeeling: Codable, Sendable, Hashable {
    public static let maxTextLength = DailyFeeling.maxTextLength

    public let dayKey: String
    public let planID: String
    public let actionID: String
    /// 记录时的计划/动作名快照，改名不丢历史；影片生成可直接取用当时的名字。
    public let planName: String
    public let actionName: String
    public var moodValue: Double
    public var text: String
    /// 照片附件引用（按添加顺序），文件由 FeelingPhotoStore 管理。
    public var photos: [FeelingPhoto]
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        dayKey: String,
        planID: String,
        actionID: String,
        planName: String,
        actionName: String,
        moodValue: Double,
        text: String = "",
        photos: [FeelingPhoto] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.dayKey = dayKey
        self.planID = planID
        self.actionID = actionID
        self.planName = planName
        self.actionName = actionName
        self.moodValue = min(1, max(0, moodValue))
        self.text = Self.truncatedText(text)
        self.photos = Array(photos.prefix(FeelingPhoto.maxCount))
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static func truncatedText(_ text: String) -> String {
        DailyFeeling.truncatedText(text)
    }
}

/// 情绪档位：由 moodValue 按区间派生，文案用英文原句 key（与 xcstrings 一致）。
public enum MoodBand: Sendable, Hashable {
    case verySad
    case sad
    case neutral
    case happy
    case veryHappy

    public init(moodValue: Double) {
        switch moodValue {
        case ..<0.2:  self = .verySad
        case ..<0.4:  self = .sad
        case ..<0.6:  self = .neutral
        case ..<0.8:  self = .happy
        default:      self = .veryHappy
        }
    }

    /// 本地化 key，直接用英文原句，与 Localizable.xcstrings 保持一致。
    public var localizationKey: String {
        switch self {
        case .verySad:   return "Very sad"
        case .sad:       return "Sad"
        case .neutral:   return "Neutral"
        case .happy:     return "Happy"
        case .veryHappy: return "Very happy"
        }
    }
}

/// 情绪档位对应的锚点色（低饱和柔和色）。存 HEX 字符串，展示层转成 Color。
public enum MoodPalette {
    /// 插值锚点：(位置, HEX)。位置从 0 到 1 递增。
    public static let anchors: [(position: Double, hex: String)] = [
        (0.00, "A08AA8"), // 灰紫 · 很难过
        (0.25, "8FA6C4"), // 雾蓝 · 难过
        (0.50, "8FC4BE"), // 雾青 · 平静
        (0.75, "E6C98C"), // 柔黄 · 愉快
        (1.00, "E8A47C"), // 柔橙 · 很愉快
    ]

    /// 在相邻锚点间做 RGB 线性插值，返回插值后的 HEX（大写 6 位）。
    /// 用于圆形与其光晕；滑条轨道不受影响。
    public static func interpolatedHex(at value: Double) -> String {
        let v = min(1, max(0, value))
        let points = anchors
        if v <= points.first!.position { return points.first!.hex }
        if v >= points.last!.position { return points.last!.hex }

        for index in 0..<(points.count - 1) {
            let lower = points[index]
            let upper = points[index + 1]
            if v >= lower.position && v <= upper.position {
                let span = upper.position - lower.position
                let t = span == 0 ? 0 : (v - lower.position) / span
                let l = rgb(lower.hex)
                let u = rgb(upper.hex)
                let r = Int((Double(l.0) + Double(u.0 - l.0) * t).rounded())
                let g = Int((Double(l.1) + Double(u.1 - l.1) * t).rounded())
                let b = Int((Double(l.2) + Double(u.2 - l.2) * t).rounded())
                return String(format: "%02X%02X%02X", r, g, b)
            }
        }
        return points.last!.hex
    }

    /// HEX 字符串转 (r, g, b)，每个分量 0...255。
    public static func rgb(_ hex: String) -> (Int, Int, Int) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6 else { return (0, 0, 0) }
        var number: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&number) else { return (0, 0, 0) }
        return (
            Int((number >> 16) & 0xFF),
            Int((number >> 8) & 0xFF),
            Int(number & 0xFF)
        )
    }
}
