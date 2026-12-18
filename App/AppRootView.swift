import SwiftUI
import UIKit

/// 单入口根视图：系统原生 TabView + Tab（计划 / 足印 / 设置）。
/// tab 栏的液态玻璃材质、选中高亮、点击/切换动画、无障碍特征全部由系统提供，
/// 不再自绘胶囊、描边、高亮块——与系统 App 的 tab 完全同源。
struct AppRootView: View {
    fileprivate enum AppTab: Hashable {
        case plan
        case history
        case settings
    }

    private let container: AppContainer
    @State private var selection: AppTab = .plan
    @Environment(\.scenePhase) private var scenePhase

    init(container: AppContainer = .shared) {
        self.container = container
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("Plans", systemImage: "checklist", value: AppTab.plan) {
                planPage
            }
            Tab("Footprints", systemImage: "shoeprints.fill", value: AppTab.history) {
                historyPage
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
        // 启动与每次回前台都先收口过期的一次性动作，再按当前启用方案重排一次：
        // pending 可能被系统清理、跨天过期，或被旧版本写入了非启用方案的残留，这里统一自愈。
        // 重排幂等且先清后排，重复调用无副作用。
        .task { await refreshOnLifecycle() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshOnLifecycle() } }
        }
        // 前台跨零点 / 系统时间显著变化：立即把过期的一次性动作标记为不启用并重排提醒。
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await refreshOnLifecycle() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await refreshOnLifecycle() }
        }
    }

    private func refreshOnLifecycle() async {
        _ = try? await container.expireOneTimeActions.execute()
        try? await container.refreshReminders.execute()
    }

    // MARK: - 分页（各自独立，减轻 body 的推断负担）

    private var planPage: some View {
        PlanMainView(
            viewModel: PlanViewModel(container: container),
            container: container
        )
    }

    private var historyPage: some View {
        CalendarView(container: container)
    }
}
