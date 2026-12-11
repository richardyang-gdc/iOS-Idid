import SwiftUI

/// 动作编辑：打卡 / 计数两类触发动作的新建与编辑。
/// 提醒不再作为独立动作类型：它在动作内嵌列表里维护，保存时写成独立的 reminder 动作（数据层保持解耦）。
///
/// 本页只负责编辑 UI 与构造动作数据，不落盘：点保存时把「触发动作 + 其提醒动作」
/// 通过 `onApply` 回写给上层草稿，存储由上层在「方案设置」点保存时统一提交。
struct ActionEditorView: View {
    @Environment(\.dismiss) private var dismiss

    private let original: ActionInstance?
    private let plan: Plan
    private let container: AppContainer
    private let onApply: (ActionInstance, [ActionInstance]) -> Void

    @State private var name: String
    @State private var note: String
    @State private var selectedKind: ActionKind
    @State private var roundsText: String
    @State private var stepText: String
    @State private var windowEnabled: Bool
    @State private var startMinutes: Int
    @State private var endMinutes: Int
    @State private var weekdays: Set<Weekday>
    @State private var isEnabled: Bool
    @State private var reminders: [ReminderDraft]
    @State private var expandedReminderID: String?

    init(
        action: ActionInstance?,
        plan: Plan,
        container: AppContainer,
        initialKind: ActionKind = .checkIn,
        onApply: @escaping (ActionInstance, [ActionInstance]) -> Void
    ) {
        self.original = action
        self.plan = plan
        self.container = container
        self.onApply = onApply

        // UI 只暴露两类触发动作；初始类型不允许 reminder。
        let kind: ActionKind = initialKind == .reminder ? .checkIn : initialKind
        let defaultConfig: ActionConfig
        switch kind {
        case .checkIn:
            defaultConfig = .checkIn(targetRounds: 1, window: nil, weekdays: [])
        case .counter:
            defaultConfig = .counter(step: 1, targetValue: nil, window: nil, weekdays: [])
        case .reminder:
            defaultConfig = .checkIn(targetRounds: 1, window: nil, weekdays: [])
        }
        let resolved = action ?? ActionInstance(name: "", config: defaultConfig)
        _name = State(initialValue: resolved.name)
        _note = State(initialValue: resolved.note)
        _selectedKind = State(initialValue: resolved.config.kind == .reminder ? kind : resolved.config.kind)
        _roundsText = State(initialValue: Self.totalText(resolved.config))
        _stepText = State(initialValue: {
            if case .counter(let step, _, _, _) = resolved.config { return String(step) }
            return "1"
        }())
        _windowEnabled = State(initialValue: resolved.config.window != nil)
        _startMinutes = State(initialValue: resolved.config.window?.startMinutes ?? 7 * 60 + 30)
        _endMinutes = State(initialValue: resolved.config.window?.endMinutes ?? 8 * 60 + 30)
        _weekdays = State(initialValue: resolved.config.weekdays)
        _isEnabled = State(initialValue: resolved.isEnabled)

        // 编辑动作时，加载挂在该动作下的提醒；新建则为空。
        if let action {
            let drafts = plan.actions.compactMap { other -> ReminderDraft? in
                guard case .reminder(let target, let lead, _) = other.config,
                      target == action.id else { return nil }
                return ReminderDraft(
                    id: other.id,
                    leadMinutes: lead,
                    text: other.reminderText ?? "",
                    isEnabled: other.isEnabled
                )
            }
            _reminders = State(initialValue: drafts)
        } else {
            _reminders = State(initialValue: [])
        }
        _expandedReminderID = State(initialValue: nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(String(localized: "Basic Info")) {
                    TextField(String(localized: "Action name"), text: $name)
                    TextField(String(localized: "Note"), text: $note, axis: .vertical)
                        .lineLimit(1...3)
                    // 类型只在新建时可选；编辑既有动作时静态展示，不呈现任何可点击外观。
                    if original == nil {
                        Picker(String(localized: "Action type"), selection: $selectedKind) {
                            Text(String(localized: "Check in")).tag(ActionKind.checkIn)
                            Text(String(localized: "Counter")).tag(ActionKind.counter)
                        }
                    } else {
                        HStack {
                            Text(String(localized: "Action type"))
                            Spacer()
                            Text(selectedKind == .counter
                                ? String(localized: "Counter")
                                : String(localized: "Check in"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                triggerSections
                windowSection
                remindersSection
                weekdaySection

                Section(String(localized: "State")) {
                    Toggle(String(localized: "Enabled"), isOn: $isEnabled)
                }
            }
            .navigationTitle(String(localized: "Action settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 系统原生圆形玻璃按钮：只放普通图标，系统自动渲染圆形底+细边框，
                // 图标颜色跟随主题。不加 .plain、不用 circle.fill。
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text(String(localized: "Cancel")))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(Text(String(localized: "Save")))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    // MARK: - 触发类字段

    private var triggerSections: some View {
        Group {
            if selectedKind == .counter {
                Section(String(localized: "Step")) {
                    TextField(String(localized: "Step per trigger"), text: $stepText)
                        .keyboardType(.numberPad)
                }
            }

            Section(selectedKind == .checkIn
                ? String(localized: "Target rounds")
                : String(localized: "Upper limit")) {
                HStack(spacing: 12) {
                    Button { stepTotal(by: -1) } label: {
                        Image(systemName: "minus.circle.fill").font(.title2)
                    }
                    .buttonStyle(.borderless)
                    .disabled(totalValue == 0)
                    .accessibilityLabel(Text(String(localized: "Decrease rounds")))

                    TextField(String(localized: "Unlimited"), text: $roundsText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: roundsText) { _, newValue in
                            let digits = newValue.filter(\.isNumber)
                            roundsText = digits.isEmpty ? "" : String(max(1, Int(digits) ?? 1))
                        }

                    Button { stepTotal(by: 1) } label: {
                        Image(systemName: "plus.circle.fill").font(.title2)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text(String(localized: "Increase rounds")))
                }
                Text(String(localized: "Leave empty for unlimited; any number is allowed."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        }
    }

    /// 有效时段：提醒按「时段结束前 N 分钟」计算，紧随其后的提醒区块与之关联。
    private var windowSection: some View {
        Section(String(localized: "Valid Time Window")) {
            Toggle(String(localized: "Only within the time window"), isOn: $windowEnabled)
                .onChange(of: windowEnabled) { _, enabled in
                    // 关掉时段就失去触发时刻，同步清掉提醒草稿，避免留下永不触发的死提醒。
                    if !enabled { reminders.removeAll() }
                }
            if windowEnabled {
                DatePicker(String(localized: "Start"), selection: binding(for: $startMinutes), displayedComponents: .hourAndMinute)
                DatePicker(String(localized: "End"), selection: binding(for: $endMinutes), displayedComponents: .hourAndMinute)
            }
        }
    }

    private var weekdaySection: some View {
        Section(String(localized: "Repeat Weekdays")) {
            HStack(spacing: 6) {
                ForEach(Weekday.displayOrder, id: \.self) { day in
                    weekdayButton(day)
                }
            }
            Text(String(localized: "No selection means every day."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func weekdayButton(_ day: Weekday) -> some View {
        let selected = weekdays.contains(day)
        return Button {
            if selected { weekdays.remove(day) } else { weekdays.insert(day) }
        } label: {
            Text(day.shortLabel)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 4)
                .frame(minWidth: 32, minHeight: 32)
                .background(
                    selected ? Color.accentColor : Color.secondary.opacity(0.15),
                    in: Capsule()
                )
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(day.fullLabel))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func binding(for minutes: Binding<Int>) -> Binding<Date> {
        Binding<Date>(
            get: {
                Calendar.current.date(from: DateComponents(
                    hour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60
                )) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }

    // MARK: - 内嵌提醒列表

    private var remindersSection: some View {
        Section {
            if windowEnabled {
                ForEach(reminders) { reminder in
                    reminderRow(reminder)
                }
                Button {
                    addReminder()
                } label: {
                    Label(String(localized: "Add reminder"), systemImage: "plus.circle")
                }
            } else {
                Text(String(localized: "Enable a valid time window first to set a reminder."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(String(localized: "Reminders"))
        } footer: {
            if windowEnabled {
                Text(String(localized: "Each reminder notifies before this action's window ends."))
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func reminderRow(_ reminder: ReminderDraft) -> some View {
        let expanded = expandedReminderID == reminder.id
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedReminderID = expanded ? nil : reminder.id
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(reminderSummary(reminder))
                        .foregroundStyle(.primary)
                    Spacer()
                    if !reminder.isEnabled {
                        Text(String(localized: "Off"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(reminderSummary(reminder)))
            .accessibilityValue(Text(expanded
                ? String(localized: "Expanded")
                : String(localized: "Collapsed")))

            if expanded {
                Picker(String(localized: "Notify before window ends"), selection: binding(for: reminder.id)) {
                    ForEach([5, 10, 15, 30], id: \.self) { minute in
                        Text(String(format: NSLocalizedString("%lld min", comment: "分钟"), minute)).tag(minute)
                    }
                }
                .pickerStyle(.segmented)

                Toggle(String(localized: "Enabled"), isOn: binding(enabledFor: reminder.id))
                    .onChange(of: enabledValue(for: reminder.id)) { _, enabled in
                        // 授权在用户打开提醒开关的当下申请，不在启动时申请。
                        if enabled {
                            Task { _ = await container.scheduling.requestAuthorization() }
                        }
                    }

                TextField(String(localized: "Optional, leave empty for default"), text: binding(textFor: reminder.id))

                Button(role: .destructive) {
                    removeReminder(id: reminder.id)
                } label: {
                    Label(String(localized: "Delete reminder"), systemImage: "trash")
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }

    private func reminderSummary(_ reminder: ReminderDraft) -> String {
        String(format: NSLocalizedString("Notify %lld min before end", comment: "提醒摘要"), reminder.leadMinutes)
    }

    private func addReminder() {
        let draft = ReminderDraft(
            id: UUID().uuidString,
            leadMinutes: 15,
            text: "",
            isEnabled: true
        )
        reminders.append(draft)
        expandedReminderID = draft.id
        Task { _ = await container.scheduling.requestAuthorization() }
    }

    private func removeReminder(id: String) {
        reminders.removeAll { $0.id == id }
        if expandedReminderID == id { expandedReminderID = nil }
    }

    private func index(of id: String) -> Int? {
        reminders.firstIndex { $0.id == id }
    }

    private func binding(for id: String) -> Binding<Int> {
        Binding(
            get: { reminders.first { $0.id == id }?.leadMinutes ?? 15 },
            set: { value in if let i = index(of: id) { reminders[i].leadMinutes = value } }
        )
    }

    private func binding(enabledFor id: String) -> Binding<Bool> {
        Binding(
            get: { reminders.first { $0.id == id }?.isEnabled ?? false },
            set: { value in if let i = index(of: id) { reminders[i].isEnabled = value } }
        )
    }

    private func binding(textFor id: String) -> Binding<String> {
        Binding(
            get: { reminders.first { $0.id == id }?.text ?? "" },
            set: { value in if let i = index(of: id) { reminders[i].text = value } }
        )
    }

    private func enabledValue(for id: String) -> Bool {
        reminders.first { $0.id == id }?.isEnabled ?? false
    }

    // MARK: - 保存

    private func save() async {
        let (trigger, reminderActions) = buildActions()
        if windowEnabled && reminders.contains(where: { $0.isEnabled }) {
            await container.scheduling.requestAuthorization()
        }
        // 回写上层草稿；落盘统一由「方案设置」的保存动作完成。
        onApply(trigger, reminderActions)
        dismiss()
    }

    /// 把表单状态构造成「触发动作 + 其提醒动作」。纯函数，供草稿回写使用。
    /// 无时段时一律不产提醒——执行器也按「无 window 跳过」，避免留下永不触发的死数据。
    private func buildActions() -> (ActionInstance, [ActionInstance]) {
        let actionID = original?.id ?? UUID().uuidString
        let config: ActionConfig
        switch selectedKind {
        case .counter:
            config = .counter(
                step: max(1, Int(stepText) ?? 1),
                targetValue: totalValue == 0 ? nil : totalValue,
                window: windowEnabled ? TimeWindow(startMinutes: startMinutes, endMinutes: endMinutes) : nil,
                weekdays: weekdays
            )
        case .checkIn, .reminder:
            config = .checkIn(
                targetRounds: totalValue == 0 ? nil : totalValue,
                window: windowEnabled ? TimeWindow(startMinutes: startMinutes, endMinutes: endMinutes) : nil,
                weekdays: weekdays
            )
        }

        let trigger = ActionInstance(
            id: actionID,
            name: name.trimmingCharacters(in: .whitespaces),
            note: note,
            config: config,
            reminderText: nil,
            isEnabled: isEnabled
        )

        var reminderActions: [ActionInstance] = []
        if windowEnabled {
            for draft in reminders {
                let reminder = ActionInstance(
                    id: draft.id,
                    name: "\(trigger.name) · \(String(localized: "Reminder"))",
                    config: .reminder(targetActionID: actionID, leadMinutes: draft.leadMinutes, sound: nil),
                    reminderText: draft.text.isEmpty ? nil : draft.text,
                    isEnabled: draft.isEnabled
                )
                reminderActions.append(reminder)
            }
        }
        return (trigger, reminderActions)
    }

    private var totalValue: Int {
        guard let value = Int(roundsText), value > 0 else { return 0 }
        return value
    }

    private func stepTotal(by delta: Int) {
        let next = totalValue + delta
        roundsText = next <= 0 ? "" : String(next)
    }

    private static func totalText(_ config: ActionConfig) -> String {
        config.displayTotal.map(String.init) ?? ""
    }
}

// MARK: - 提醒编辑草稿

private struct ReminderDraft: Identifiable {
    let id: String
    var leadMinutes: Int
    var text: String
    var isEnabled: Bool
}
