import SwiftUI

/// 当日「当下感受」编辑页。以 push 方式从历史页进入。
/// - 顶部圆形：圆心实色 + 向外光晕，颜色随情绪值连续渐变（已授权自绘）。
/// - 圆形下方情绪词：按五档跳变，跟随 `.primary`。
/// - 系统 Slider：浅灰轨道 + 白色圆滑块，不随情绪变色、不吸附五档。
/// - 右上角打勾保存；系统返回 / 左缘右划均不保存。
struct FeelingEditorView: View {
    private let container: AppContainer
    private let dayKey: String
    @Environment(\.dismiss) private var dismiss

    @State private var moodValue: Double
    @State private var text: String
    @State private var isLoading = true

    private let initialHadFeeling: Bool

    init(container: AppContainer, dayKey: String, existing: DailyFeeling?) {
        self.container = container
        self.dayKey = dayKey
        self._moodValue = State(initialValue: existing?.moodValue ?? 0.5)
        self._text = State(initialValue: existing?.text ?? "")
        self.initialHadFeeling = existing != nil
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 24) {
                    moodOrb
                    moodWord
                    sliderRow
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }

            Section {
                TextField(String(localized: "A thought about now (optional)"), text: $text)
                    .textFieldStyle(.plain)
            }

            if initialHadFeeling {
                Section {
                    Button(role: .destructive) {
                        Task { await clearFeeling() }
                    } label: {
                        Text(String(localized: "Clear feeling"))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
        .navigationTitle(String(localized: "How you feel"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    Image("DoneCheckmark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                        .foregroundStyle(Color.accentColor)
                }
                .accessibilityLabel(Text(String(localized: "Save")))
            }
        }
        .opacity(isLoading ? 0 : 1)
        .task { isLoading = false }
    }

    // MARK: - 圆形 + 光晕（自绘，已授权）

    private var moodOrb: some View {
        let hex = MoodPalette.interpolatedHex(at: moodValue)
        let color = Color(hex: hex)
        return ZStack {
            // 外层光晕：中心色带透明度向外扩散。
            Circle()
                .fill(
                    RadialGradient(
                        colors: [color.opacity(0.55), color.opacity(0.18), color.opacity(0)],
                        center: .center,
                        startRadius: 0,
                        endRadius: 150
                    )
                )
                .frame(width: 300, height: 300)
                .allowsHitTesting(false)
            // 内层实心圆。
            Circle()
                .fill(color)
                .frame(width: 170, height: 170)
        }
        .frame(height: 300)
    }

    private var moodWord: some View {
        Text(LocalizedStringKey(MoodBand(moodValue: moodValue).localizationKey))
            .font(.title2.weight(.medium))
            .foregroundStyle(.primary)
            .animation(nil, value: moodValue) // 文字按档位跳变，不做逐帧动画
    }

    // MARK: - 滑条

    private var sliderRow: some View {
        VStack(spacing: 8) {
            Slider(value: $moodValue, in: 0...1)
                // 浅灰轨道：系统 tint 覆盖填充色；白色圆滑块由系统默认渲染。
                .tint(Color(uiColor: .systemGray4))
            HStack {
                Text(String(localized: "Very sad"))
                Spacer()
                Text(String(localized: "Very happy"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
    }

    // MARK: - 动作

    private func save() async {
        let feeling = DailyFeeling(dayKey: dayKey, moodValue: moodValue, text: text)
        try? await container.feelingRepo.save(feeling)
        dismiss()
    }

    private func clearFeeling() async {
        try? await container.feelingRepo.delete(dayKey: dayKey)
        dismiss()
    }
}
