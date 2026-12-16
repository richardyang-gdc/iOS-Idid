import SwiftUI

/// 外观偏好。system 跟随系统；light/dark 强制指定。rawValue 存 @AppStorage。
enum AppTheme: String {
    case system
    case light
    case dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 全局设置页：外观切换 + 灵动岛开关与自定义内容，全部用系统原生 Form/Toggle/Picker/Menu。
struct SettingsView: View {
    @AppStorage("idid.appTheme") private var themeRaw = AppTheme.system.rawValue
    @State private var settings = LiveActivitySettingsStore.load()
    @FocusState private var isCustomTextFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $themeRaw) {
                        Text("Follow system").tag(AppTheme.system.rawValue)
                        Text("Light").tag(AppTheme.light.rawValue)
                        Text("Dark").tag(AppTheme.dark.rawValue)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle("Show on Dynamic Island", isOn: $settings.isEnabled)
                        .tint(.accentColor)

                    if settings.isEnabled {
                        HStack(spacing: 8) {
                            TextField("Custom Dynamic Island text", text: $settings.customText)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .focused($isCustomTextFocused)

                            Menu {
                                Picker("Position", selection: $settings.customPosition) {
                                    Text("Lock Screen top").tag(LiveActivityCustomPosition.top)
                                    Text("Lock Screen bottom").tag(LiveActivityCustomPosition.bottom)
                                }
                            } label: {
                                HStack(spacing: 2) {
                                    Text(positionLabel(settings.customPosition))
                                    Image(systemName: "chevron.down")
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                }
            }
            .onTapGesture {
                // 点击表单空白处时放弃输入框焦点，系统随即收起键盘。
                isCustomTextFocused = false
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: settings) { _, _ in
                LiveActivitySettingsStore.save(settings)
                Task { await PlanLiveActivityController.refreshFromCurrentState() }
            }
        }
    }

    private func positionLabel(_ position: LiveActivityCustomPosition) -> String {
        switch position {
        case .top: return String(localized: "Lock Screen top")
        case .bottom: return String(localized: "Lock Screen bottom")
        case .compactOnly: return String(localized: "Lock Screen top")
        }
    }
}
