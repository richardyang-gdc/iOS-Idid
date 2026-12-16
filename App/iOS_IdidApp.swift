import SwiftUI

@main
struct iOS_IdidApp: App {
    @AppStorage("idid.appTheme") private var themeRaw = AppTheme.system.rawValue

    var body: some Scene {
        WindowGroup {
            AppRootView()
                // 主题偏好作用于整个 App：system 传 nil 跟随系统，light/dark 强制指定。
                .preferredColorScheme(AppTheme(rawValue: themeRaw)?.colorScheme)
        }
    }
}
