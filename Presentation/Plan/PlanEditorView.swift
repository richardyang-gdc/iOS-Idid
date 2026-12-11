import SwiftUI

/// 「计划设置」弹窗：点主页卡片计划名进入（编辑），或点＋进入（新建），直接是编辑态。
///
/// 草稿化：整个编辑会话只操作一份 `PlanDraft` 副本——改名、提醒文本、动作增删改排序、
/// 以及点动作进去编辑的结果，全部先进草稿。左上「取消」丢弃草稿（存储零改动），
/// 右上「保存」才通过 use case 一次性落盘并刷新提醒排程。删除计划是即时操作，不走草稿。
///
/// 新建模式（`isNew`）：草稿由空 `Plan` 构造，不显示删除按钮；保存后把新计划设为当前启用。
struct PlanEditorView: View {
    @Environment(\.dismiss) private var dismiss
    private let container: AppContainer
    private let onSaved: () -> Void
    private let initialPlanID: String?
    private let isNew: Bool

    @State private var draft: PlanDraft?
    @State private var originalName = ""
    @State private var editingAction: ActionInstance?
    @State private var showNewAction = false
    @State private var pendingDeleteID: String?

    init(
        container: AppContainer,
        initialPlanID: String? = nil,
        isNew: Bool = false,
        onSaved: @escaping () -> Void
    ) {
        self.container = container
        self.onSaved = onSaved
        self.initialPlanID = initialPlanID
        self.isNew = isNew
    }

    var body: some View {
        NavigationStack {
            List {
                Section(String(localized: "Basic Info")) {
                    TextField(String(localized: "Plan name"), text: bindingName)
                    TextField(String(localized: "Default reminder text (optional)"), text: bindingReminderText, axis: .vertical)
                        .lineLimit(1...3)
                }

                Section(String(localized: "Actions")) {
                    if let draft {
                        ForEach(draft.triggerActions) { action in
                            actionRow(action, draft: draft)
                                // 自定义左滑删除：只放垃圾桶图标，不显示系统默认的「删除」文字。
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        deleteTrigger(id: action.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .tint(.red)
                                }
                        }
                        // iOS 16+：.onMove 在非编辑态下也支持长按拖动排序。
                        // 不启用 editMode——它会禁用点击与 swipeActions。
                        .onMove { source, destination in
                            self.draft?.moveTrigger(from: source, to: destination)
                        }
                    }
                    Button {
                        showNewAction = true
                    } label: {
                        Label(String(localized: "Add action"), systemImage: "plus")
                    }
                }

                if !isNew {
                    Section {
                        Button(String(localized: "Delete this plan"), role: .destructive) {
                            guard let id = draft?.id else { return }
                            pendingDeleteID = id
                        }
                    }
                }
            }
            .navigationTitle(isNew
                ? String(localized: "New plan")
                : String(localized: "Plan settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) { Task { await saveAndDismiss() } }
                }
            }
            .sheet(item: $editingAction) { action in
                actionEditor(action: action)
            }
            .sheet(isPresented: $showNewAction) {
                actionEditor(action: nil)
            }
            .alert(String(localized: "Delete plan"), isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            )) {
                Button(String(localized: "Cancel"), role: .cancel) { pendingDeleteID = nil }
                Button(String(localized: "Delete"), role: .destructive) {
                    guard let id = pendingDeleteID else { return }
                    Task {
                        try? await container.managePlan.deletePlan(id: id)
                        pendingDeleteID = nil
                        onSaved()
                        dismiss()
                    }
                }
            } message: {
                Text(String(localized: "Delete this plan? Past records remain in history but cannot be reused."))
            }
            .task { await loadDraft() }
        }
    }

    // MARK: - 草稿加载 / 保存

    private func loadDraft() async {
        if isNew {
            // 新建：空计划草稿，保存时回退名用「新建计划」。
            originalName = String(localized: "New plan")
            draft = PlanDraft(plan: Plan(name: ""))
            return
        }
        let plans = (try? await container.planRepo.loadAll()) ?? []
        let target: Plan?
        if let initial = initialPlanID {
            target = plans.first { $0.id == initial }
        } else {
            let activeID = try? await container.activeStore.loadID()
            target = plans.first { $0.id == activeID } ?? plans.first
        }
        if let plan = target {
            originalName = plan.name
            draft = PlanDraft(plan: plan)
        }
    }

    /// 保存草稿（含提醒排程刷新）再关闭；新建模式保存后把新计划设为当前启用。
    /// 取消路径不调用此方法，存储零改动。
    private func saveAndDismiss() async {
        guard let draft else {
            dismiss()
            return
        }
        let plan = draft.commit(fallbackName: originalName)
        try? await container.managePlan.save(plan)
        if isNew { try? await container.managePlan.activate(id: plan.id) }
        onSaved()
        dismiss()
    }

    // MARK: - 草稿绑定

    private var bindingName: Binding<String> {
        Binding(
            get: { draft?.name ?? "" },
            set: { value in draft?.name = value }
        )
    }

    private var bindingReminderText: Binding<String> {
        Binding(
            get: { draft?.reminderText ?? "" },
            set: { value in draft?.reminderText = value }
        )
    }

    // MARK: - 动作编辑

    @ViewBuilder
    private func actionEditor(action: ActionInstance?) -> some View {
        if let draft {
            // 传一个由草稿派生的临时 Plan，仅供动作编辑页读取该动作已挂的提醒；
            // 编辑页不再持有存储写入职责。
            let plan = Plan(id: draft.id, name: draft.name, reminderText: draft.reminderText, actions: draft.actions)
            ActionEditorView(action: action, plan: plan, container: container) { trigger, reminders in
                self.draft?.apply(action: trigger, reminders: reminders)
            }
        }
    }

    private func actionRow(_ action: ActionInstance, draft: PlanDraft) -> some View {
        let hasReminder = draft.hasReminder(for: action.id)
        // 用 Button 而非 onTapGesture：套共享按压样式，让整行按下时有反馈；
        // 外层 swipeActions / onMove 不受影响。
        return Button {
            editingAction = action
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.name)
                    Text(Self.timeText(action))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // 铃铛、状态、拖拽三个图标统一放进等高框里居中：
                // 不同 SF Symbol 的 glyph 度量不一致（尤其 switch.2 停用态），
                // 单靠外层 HStack 居中仍会看出纵向错位。
                HStack(spacing: 10) {
                    if hasReminder {
                        Image(systemName: "bell")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel(Text(String(localized: "Reminder")))
                            .frame(height: 20, alignment: .center)
                    }
                    // 启用/停用状态：开关图标（实心=启用、空心=停用）。
                    // 刻意不用勾，避免与主页「已完成」绿勾混淆。
                    Image(systemName: action.isEnabled ? "switch.2.fill" : "switch.2")
                        .font(.caption)
                        .foregroundStyle(action.isEnabled ? Color.green : Color.secondary)
                        .accessibilityLabel(Text(action.isEnabled
                            ? String(localized: "Enabled")
                            : String(localized: "Disabled")))
                        .frame(height: 20, alignment: .center)
                    // 三行拖拽图标：提示可长按调整顺序（拖动由系统 .onMove 提供）。
                    Image(systemName: "line.3.horizontal")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                        .frame(height: 20, alignment: .center)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressButtonStyle())
    }

    /// 第二行只显示有效时段：无时段=全天；星期为空=每天。
    private static func timeText(_ action: ActionInstance) -> String {
        guard let window = action.config.window else {
            return String(localized: "All day")
        }
        let start = String(format: "%02d:%02d", window.startMinutes / 60, window.startMinutes % 60)
        let end = String(format: "%02d:%02d", window.endMinutes / 60, window.endMinutes % 60)
        return "\(start)–\(end) · \(weekdayText(action.config.weekdays))"
    }

    private static func weekdayText(_ weekdays: Set<Weekday>) -> String {
        guard !weekdays.isEmpty else { return String(localized: "Every day") }
        return Weekday.displayOrder
            .filter { weekdays.contains($0) }
            .map(\.shortLabel)
            .joined()
    }

    // MARK: - 草稿操作

    /// 按 ID 删除触发动作并级联删提醒（供左滑删除调用）。
    private func deleteTrigger(id: String) {
        guard let draft else { return }
        var updated = draft
        updated.removeTrigger(id: id)
        self.draft = updated
    }

}
