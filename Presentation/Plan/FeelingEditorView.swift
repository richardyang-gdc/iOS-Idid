import SwiftUI
import RyUI

/// 当日「当下感受」编辑页。以 push 方式从历史页进入。
/// - 顶部圆形：圆心实色 + 向外光晕，颜色随情绪值连续渐变（已授权自绘）。
/// - 圆形下方情绪词：按五档跳变，跟随 `.primary`。
/// - 系统 Slider：浅灰轨道 + 系统默认滑块，不随情绪变色、不吸附五档。
/// - 文本可换行；右上角打勾保存，系统返回 / 左缘右划均不保存。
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
        self._text = State(initialValue: DailyFeeling.truncatedText(existing?.text ?? ""))
        self.initialHadFeeling = existing != nil
    }

    /// 粘贴进来的内容在这一层统一截断到上限，输入时计数也会同步更新。
    private var textBinding: Binding<String> {
        Binding(
            get: { text },
            set: { text = DailyFeeling.truncatedText($0) }
        )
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
                // 系统原生多行输入框：与计划/动作里的备注写法一致，允许手动换行。
                VStack(alignment: .leading, spacing: 4) {
                    TextField(String(localized: "A thought about now (optional)"), text: textBinding, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(3...8)

                    // 计数放在输入框下方、框外右对齐，不占用输入区宽度。
                    Text(verbatim: "(\(text.count) / \(DailyFeeling.maxTextLength))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }

            if initialHadFeeling {
                Section {
                    // 第二种确认：系统 Menu 气泡，锚定本行弹出，点气泡外即取消。
                    ConfirmMenu(
                        confirmTitle: "Clear current feeling"
                    ) {
                        Task { await clearFeeling() }
                    } label: {
                        Text(String(localized: "Clear feeling"))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .navigationTitle(String(localized: "How you feel"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 与其它页一致：系统对勾按钮，图标颜色由系统按主题渲染，不写死颜色。
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    Image("DoneCheckmark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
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
            // 系统 Slider：tint 只改轨道填充色，把系统默认蓝色改成浅灰，不改白色 thumb。
            // iOS 26 无改 thumb 形状的原生 API，thumb 保持系统样式。
            Slider(value: $moodValue, in: 0...1)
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
