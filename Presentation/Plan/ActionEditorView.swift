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
    /// 「不重复」：一次性动作，只在设置当天有效；与 weekdays 互斥。
    @State private var isOneTime: Bool
    @State private var isEnabled: Bool
    @State private var reminders: [ReminderDraft]
    /// 进入页面时的表单快照：返回 / 关闭时与当前值比较，判断是否需要提示放弃修改。
    @State private var initialSnapshot: ActionEditorSnapshot
    @State private var showDiscardAlert = false
    /// 点提醒行进入二级页编辑自定义文本（文本保留，但不占主行空间）。
    @State private var editingTextID: String?
    /// 是否需要自带 NavigationStack。push 呈现时外层已有导航栈，传 false；
    /// sheet 呈现（新建动作）时传 true，否则没有导航栏承载标题与保存按钮。
    private let needsOwnNavigationStack: Bool

    init(
        action: ActionInstance?,
        plan: Plan,
        container: AppContainer,
        needsOwnNavigationStack: Bool = true,
        initialKind: ActionKind = .checkIn,
        onApply: @escaping (ActionInstance, [ActionInstance]) -> Void
    ) {
        self.original = action
        self.plan = plan
        self.container = container
        self.needsOwnNavigationStack = needsOwnNavigationStack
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
        let initialKind: ActionKind = resolved.config.kind == .reminder ? kind : resolved.config.kind
        let initialRoundText = Self.totalText(resolved.config)
        let initialStepText: String = {
            if case .counter(let step, _, _, _) = resolved.config { return String(step) }
            return "1"
        }()
        let initialWindowEnabled = resolved.config.window != nil
        let initialOneTime = resolved.oneTimeDayKey != nil
        let initialStart = resolved.config.window?.startMinutes ?? 7 * 60 + 30
        let initialEnd = resolved.config.window?.endMinutes ?? 8 * 60 + 30
        let initialReminders: [ReminderDraft]

        // 编辑动作时，加载挂在该动作下的提醒；新建则为空。
        if let action {
            initialReminders = plan.actions.compactMap { other -> ReminderDraft? in
                guard case .reminder(let target, let lead, _) = other.config,
                      target == action.id else { return nil }
                return ReminderDraft(
                    id: other.id,
                    timing: other.resolvedReminderTiming,
                    leadMinutes: lead,
                    text: other.reminderText ?? ""
                )
            }
        } else {
            initialReminders = []
        }

        _name = State(initialValue: resolved.name)
        _note = State(initialValue: resolved.note)
        _selectedKind = State(initialValue: initialKind)
        _roundsText = State(initialValue: initialRoundText)
        _stepText = State(initialValue: initialStepText)
        _windowEnabled = State(initialValue: initialWindowEnabled)
        _startMinutes = State(initialValue: initialStart)
        _endMinutes = State(initialValue: initialEnd)
        _weekdays = State(initialValue: resolved.config.weekdays)
        _isOneTime = State(initialValue: initialOneTime)
        _isEnabled = State(initialValue: resolved.isEnabled)
        _reminders = State(initialValue: initialReminders)
        _initialSnapshot = State(initialValue: ActionEditorSnapshot(
            name: resolved.name,
            note: resolved.note,
            kind: initialKind,
            roundsText: initialRoundText,
            stepText: initialStepText,
            windowEnabled: initialWindowEnabled,
            startMinutes: initialStart,
            endMinutes: initialEnd,
            weekdays: resolved.config.weekdays,
            isOneTime: initialOneTime,
            isEnabled: resolved.isEnabled,
            reminders: initialReminders
        ))
    }

    var body: some View {
        Group {
            if needsOwnNavigationStack {
                NavigationStack { editorForm }
            } else {
                // push 场景：外层已有 NavigationStack，复用它，避免嵌套导航栈。
                editorForm
            }
        }
    }

    @ViewBuilder
    private var editorForm: some View {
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
                    .tint(.accentColor) // 开启态主题蓝（系统强调色），关闭态系统原生灰。
            }
        }
        .navigationTitle(String(localized: "Action settings"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // push 场景用系统返回箭头，隐藏 X；sheet 场景（新建）保留 X 关闭。
            if needsOwnNavigationStack {
                // 系统原生圆形玻璃按钮：只放普通图标，系统自动渲染圆形底+细边框，
                // 图标颜色跟随主题。不加 .plain、不用 circle.fill。
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        requestClose()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text(String(localized: "Cancel")))
                }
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
        // 点提醒行的文本图标进入二级页编辑自定义文本。
        .navigationDestination(item: $editingTextID) { id in
            reminderTextEditor(id)
        }
        .discardChangesGuard(
            hasChanges: hasUnsavedChanges,
            isPresented: $showDiscardAlert,
            isPush: !needsOwnNavigationStack
        ) {
            dismiss()
        }
    }

    /// 是否存在尚未保存的修改：与进入页面时的快照逐项比较。
    private var hasUnsavedChanges: Bool {
        ActionEditorSnapshot(
            name: name,
            note: note,
            kind: selectedKind,
            roundsText: roundsText,
            stepText: stepText,
            windowEnabled: windowEnabled,
            startMinutes: startMinutes,
            endMinutes: endMinutes,
            weekdays: weekdays,
            isOneTime: isOneTime,
            isEnabled: isEnabled,
            reminders: reminders
        ) != initialSnapshot
    }

    /// 关闭入口（sheet 的 X）：有修改先确认，无修改直接离开。
    /// push 场景由 discardChangesGuard 接管系统返回按钮与左缘右滑。
    private func requestClose() {
        if hasUnsavedChanges {
            showDiscardAlert = true
        } else {
            dismiss()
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
                        Image(systemName: "minus")
                    }
                    .tint(.primary)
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
                        Image(systemName: "plus")
                    }
                    .tint(.primary)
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
                .tint(.accentColor) // 开启态主题蓝（系统强调色），关闭态系统原生灰。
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
            HStack(spacing: 4) {
                ForEach(Weekday.displayOrder, id: \.self) { day in
                    weekdayButton(day)
                }
                // 周日后面：不重复（一次性动作，只在当日有效）。
                oneTimeButton
            }
            Text(String(localized: "No selection means every day. No repeat is valid only today."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func weekdayButton(_ day: Weekday) -> some View {
        let selected = weekdays.contains(day) && !isOneTime
        return Button {
            if selected {
                weekdays.remove(day)
            } else {
                weekdays.insert(day)
                isOneTime = false
            }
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
                // 选中=主题蓝底（与 Toggle 开启态同色）+ 反色字；未选中=主题主色字。语义色跟随主题。
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(day.fullLabel))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// 「不重复」胶囊：与星期互斥；再点一次取消，回到「不选=每天」。
    private var oneTimeButton: some View {
        let selected = isOneTime
        return Button {
            if selected {
                isOneTime = false
            } else {
                isOneTime = true
                weekdays.removeAll()
            }
        } label: {
            Text(String(localized: "No repeat"))
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 4)
                .frame(minWidth: 32, minHeight: 32)
                .background(
                    selected ? Color.accentColor : Color.secondary.opacity(0.15),
                    in: Capsule()
                )
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(String(localized: "No repeat")))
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
                        // 左滑删除（系统原生 swipeActions）。
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                removeReminder(id: reminder.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                }
                Button {
                    addReminder()
                } label: {
                    Label(String(localized: "Add reminder"), systemImage: "plus")
                        .foregroundStyle(.primary)
                }
                // .plain 拆掉 List 外层蓝色 tint，让 .primary 跟随主题生效。
                .buttonStyle(.plain)
            } else {
                Text(String(localized: "Enable a valid time window first to set a reminder."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(String(localized: "Reminders"))
        } footer: {
            if windowEnabled {
                Text(String(localized: "Each reminder fires at the chosen time relative to the action's window."))
                    .font(.caption)
            }
        }
    }

    /// 单条提醒：一行放「时机下拉 + 分钟下拉 + 启用开关」，点箭头进二级页编辑文本。
    private func reminderRow(_ reminder: ReminderDraft) -> some View {
        HStack(spacing: 8) {
            // 系统原生 Picker（.menu 下拉），和动作类型选择同源，只放图标不写死颜色。
            // .menu 下拉默认用蓝色 tint；.tint(.primary) 让文字跟随主题（浅黑深白）。
            Picker("", selection: binding(timingFor: reminder.id)) {
                Text(String(localized: "After start")).tag(ReminderTiming.afterStart)
                Text(String(localized: "Before end")).tag(ReminderTiming.beforeEnd)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(.primary)
            .frame(minWidth: 0)

            Picker("", selection: binding(for: reminder.id)) {
                ForEach([0, 5, 10, 15, 30], id: \.self) { minute in
                    Text(String(format: NSLocalizedString("%lld min", comment: "分钟"), minute)).tag(minute)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(.primary)
            .frame(minWidth: 0)

            Spacer(minLength: 4)

            // 进二级页编辑自定义文本：有文本时用实心气泡图标提示，否则空心。
            Button {
                editingTextID = reminder.id
            } label: {
                Image(systemName: reminder.text.isEmpty ? "bubble" : "bubble.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(String(localized: "Reminder text")))
        }
    }

    /// 二级页：编辑该条提醒的自定义文本；存回草稿，保存动作统一落盘。
    @ViewBuilder
    private func reminderTextEditor(_ id: String) -> some View {
        if let reminder = reminders.first(where: { $0.id == id }) {
            Form {
                Section(String(localized: "Reminder text")) {
                    TextField(
                        // 留空走默认：把通知实际会用的文案作为占位提示，不写进草稿。
                        String(format: NSLocalizedString("Leave empty for default: %@", comment: "提醒文本占位"), defaultReminderText),
                        text: binding(textFor: reminder.id),
                        axis: .vertical
                    )
                    .lineLimit(1...3)
                }
            }
            .navigationTitle(String(localized: "Reminder"))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// 提醒留空时的默认文本：与通知实际文案同一条覆盖链，用作 TextField 占位提示。
    private var defaultReminderText: String {
        if let action = original {
            return ReminderTextResolver.resolve(plan: plan, monitored: action)
        }
        // 新建动作：动作名取当前输入框的实时值。
        let monitored = ActionInstance(name: name, config: .checkIn(targetRounds: 1, window: nil, weekdays: []))
        return ReminderTextResolver.resolve(plan: plan, monitored: monitored)
    }

    private func addReminder() {
        let draft = ReminderDraft(
            id: UUID().uuidString,
            timing: .afterStart,
            leadMinutes: 0,
            text: ""
        )
        reminders.append(draft)
        Task { _ = await container.scheduling.requestAuthorization() }
    }

    private func removeReminder(id: String) {
        reminders.removeAll { $0.id == id }
        if editingTextID == id { editingTextID = nil }
    }

    private func index(of id: String) -> Int? {
        reminders.firstIndex { $0.id == id }
    }

    private func binding(timingFor id: String) -> Binding<ReminderTiming> {
        Binding(
            get: { reminders.first { $0.id == id }?.timing ?? .beforeEnd },
            set: { value in if let i = index(of: id) { reminders[i].timing = value } }
        )
    }

    private func binding(for id: String) -> Binding<Int> {
        Binding(
            get: { reminders.first { $0.id == id }?.leadMinutes ?? 15 },
            set: { value in if let i = index(of: id) { reminders[i].leadMinutes = value } }
        )
    }

    private func binding(textFor id: String) -> Binding<String> {
        Binding(
            get: { reminders.first { $0.id == id }?.text ?? "" },
            set: { value in if let i = index(of: id) { reminders[i].text = value } }
        )
    }

    // MARK: - 保存

    private func save() async {
        let (trigger, reminderActions) = buildActions()
        if windowEnabled && !reminders.isEmpty {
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
        let todayKey = Date().dayKey(calendar: .current)
        // 一次性动作的生效日：
        // - 新选「不重复」→ 以保存当天为生效日；
        // - 原本是一次性且已过期，用户手动重新打开 → 有效期刷新为今天；
        // - 原本是一次性且仍停用（或陈旧数据仍启用但已过期）→ 保留原日期，维持过期状态。
        let resolvedOneTimeDayKey: String? = {
            guard isOneTime else { return nil }
            if let stored = original?.oneTimeDayKey {
                if isEnabled && stored < todayKey && original?.isEnabled == false {
                    return todayKey
                }
                return stored
            }
            return todayKey
        }()
        let config: ActionConfig
        switch selectedKind {
        case .counter:
            config = .counter(
                step: max(1, Int(stepText) ?? 1),
                targetValue: totalValue == 0 ? nil : totalValue,
                window: windowEnabled ? TimeWindow(startMinutes: startMinutes, endMinutes: endMinutes) : nil,
                weekdays: isOneTime ? [] : weekdays
            )
        case .checkIn, .reminder:
            config = .checkIn(
                targetRounds: totalValue == 0 ? nil : totalValue,
                window: windowEnabled ? TimeWindow(startMinutes: startMinutes, endMinutes: endMinutes) : nil,
                weekdays: isOneTime ? [] : weekdays
            )
        }

        let trigger = ActionInstance(
            id: actionID,
            name: name.trimmingCharacters(in: .whitespaces),
            note: note,
            config: config,
            reminderText: nil,
            isEnabled: isEnabled,
            oneTimeDayKey: resolvedOneTimeDayKey
        )

        var reminderActions: [ActionInstance] = []
        if windowEnabled {
            for draft in reminders {
                let reminder = ActionInstance(
                    id: draft.id,
                    name: "\(trigger.name) · \(String(localized: "Reminder"))",
                    config: .reminder(targetActionID: actionID, leadMinutes: draft.leadMinutes, sound: nil),
                    reminderText: draft.text.isEmpty ? nil : draft.text,
                    reminderTiming: draft.timing,
                    // 提醒不再有独立启用开关：存在即启用，取消靠左滑删除。
                    isEnabled: true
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

// MARK: - 编辑态快照

/// 动作编辑表单的完整可比较快照，仅供离开时判断是否有修改。
private struct ActionEditorSnapshot: Equatable {
    var name: String
    var note: String
    var kind: ActionKind
    var roundsText: String
    var stepText: String
    var windowEnabled: Bool
    var startMinutes: Int
    var endMinutes: Int
    var weekdays: Set<Weekday>
    var isOneTime: Bool
    var isEnabled: Bool
    var reminders: [ReminderDraft]
}

// MARK: - 提醒编辑草稿

private struct ReminderDraft: Identifiable, Equatable {
    let id: String
    var timing: ReminderTiming
    var leadMinutes: Int
    var text: String
}
