import SwiftUI

/// 从 MoodPalette 的 HEX 色值构造 SwiftUI Color，供情绪圆点与光晕共用。
extension Color {
    init(hex: String) {
        let (r, g, b) = MoodPalette.rgb(hex)
        self.init(
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255
        )
    }
}
