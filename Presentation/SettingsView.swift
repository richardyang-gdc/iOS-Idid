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
                            // 图标菜单：提醒 / 重要 / 注意，图标与选中态用主题色。
                            Menu {
                                Picker("Icon", selection: $settings.customIcon) {
                                    Label(String(localized: "Reminder"), systemImage: LiveActivityCustomIcon.reminder.symbolName)
                                        .tag(LiveActivityCustomIcon.reminder)
                                    Label(String(localized: "Important"), systemImage: LiveActivityCustomIcon.important.symbolName)
                                        .tag(LiveActivityCustomIcon.important)
                                    Label(String(localized: "Attention"), systemImage: LiveActivityCustomIcon.attention.symbolName)
                                        .tag(LiveActivityCustomIcon.attention)
                                }
                            } label: {
                                Image(systemName: settings.customIcon.symbolName)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()

                            TextField("Custom Dynamic Island text", text: $settings.customText)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .focused($isCustomTextFocused)

                            // 位置菜单：顶部 / 底部 / 停用。
                            Menu {
                                Picker("Position", selection: $settings.customPosition) {
                                    Text("Top").tag(LiveActivityCustomPosition.top)
                                    Text("Bottom").tag(LiveActivityCustomPosition.bottom)
                                    Text("Off").tag(LiveActivityCustomPosition.disabled)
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
        case .top: return String(localized: "Top")
        case .bottom: return String(localized: "Bottom")
        case .disabled: return String(localized: "Off")
        case .compactOnly: return String(localized: "Top")
        }
    }
}
