import SwiftUI

/// 单入口根视图：系统原生 TabView + Tab（计划 / 足印）。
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
