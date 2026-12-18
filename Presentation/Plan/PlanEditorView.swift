import SwiftUI
import RyUI

/// 「计划设置」弹窗：点主页卡片计划名进入（编辑），或点＋进入（新建），直接是编辑态。
///
/// 草稿化：整个编辑会话只操作一份 `PlanDraft` 副本——改名、提醒文本、动作增删改排序、
/// 以及点动作进去编辑的结果，全部先进草稿。左上「取消」丢弃草稿（存储零改动），
/// 右上「保存」才通过 use case 一次性落盘并刷新提醒排程。删除计划是即时操作，不走草稿。
///
/// 动作编辑页的导航目的地：只携带 Hashable 值（新建 / 编辑某动作的 id），
/// 不直接持有会在 pop 中途被清空的 ActionInstance。
/// 这样 destination 闭包只依赖稳定的 route，消除手势返回时导航路径重算导致的重复转场。
private enum ActionEditorRoute: Hashable {
    case new
    case edit(String)
}

/// 新建模式（`isNew`）：草稿由空 `Plan` 构造，不显示删除按钮；保存后把新计划设为当前启用。
struct PlanEditorView: View {
    @Environment(\.dismiss) private var dismiss
    private let container: AppContainer
    private let onSaved: () -> Void
    private let initialPlanID: String?
    private let isNew: Bool
    /// 是否需要自带 NavigationStack。push 呈现时外层已有导航栈，传 false；
    /// 独立呈现时传 true。与 ActionEditorView 的同类处理保持一致。
    private let needsOwnNavigationStack: Bool

    @State private var draft: PlanDraft?
    /// 进入页面时的草稿快照，仅用于判断是否有未保存修改（返回时是否需要确认）。
    @State private var initialDraft: PlanDraft?
    @State private var originalName = ""
    /// 返回 / 关闭时若存在未保存修改，先弹确认是否放弃。
    @State private var showDiscardAlert = false
    /// 新建 / 编辑动作共用的单一导航状态源，配合一条 navigationDestination(item:)。
    @State private var actionRoute: ActionEditorRoute?
    @State private var pendingDeleteID: String?

    init(
        container: AppContainer,
        initialPlanID: String? = nil,
        isNew: Bool = false,
        needsOwnNavigationStack: Bool = true,
        onSaved: @escaping () -> Void
    ) {
        self.container = container
        self.onSaved = onSaved
        self.initialPlanID = initialPlanID
        self.isNew = isNew
        self.needsOwnNavigationStack = needsOwnNavigationStack

        // 新建草稿在 init 就位，不依赖 .task 异步初始化。
        // 否则 push「添加动作」再 pop 回来时若 .task 重跑，会用空草稿覆盖用户已输入的名字。
        if isNew {
            _originalName = State(initialValue: String(localized: "New plan"))
            let emptyDraft = PlanDraft(plan: Plan(name: ""))
            _draft = State(initialValue: emptyDraft)
            _initialDraft = State(initialValue: emptyDraft)
        }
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
                    actionRoute = .new
                } label: {
                    Label(String(localized: "Add action"), systemImage: "plus")
                        .foregroundStyle(.primary)
                }
                // 系统 List 的 Button 会在外层套蓝色 tint，盖掉 label 的语义色；
                // .plain 拆掉该层，让 .primary 生效（浅黑深白、跟随主题）。
                .buttonStyle(.plain)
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
            // push 场景用系统返回箭头，隐藏 X；独立呈现保留 X 关闭。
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
                    Task { await saveAndDismiss() }
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel(Text(String(localized: "Save")))
                // 计划名为空（含纯空格）不可保存；与动作设置页的保存规则一致。
                .disabled((draft?.name.trimmingCharacters(in: .whitespaces).isEmpty ?? true))
            }
        }
        // 新建 / 编辑动作统一为单一 Hashable 状态源驱动的 push。
        // 用 navigationDestination(item:) 而非 isPresented + 派生 binding：
        // destination 闭包只依赖传入的 route，不再捕获会被 pop 中途清空的 optional，
        // 消除手势右滑返回时导航路径重算导致的重复转场。
        .navigationDestination(item: $actionRoute) { route in
            switch route {
            case .new:
                actionEditor(action: nil)
            case .edit(let id):
                if let action = draft?.triggerActions.first(where: { $0.id == id }) {
                    actionEditor(action: action)
                }
            }
        }
        .discardChangesGuard(
            hasChanges: hasUnsavedChanges,
            isPresented: $showDiscardAlert,
            isPush: !needsOwnNavigationStack
        ) {
            dismiss()
        }
        .confirmAlert(
            "Delete plan",
            isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            ),
            message: "Delete this plan? Past records remain in history but cannot be reused.",
            confirmTitle: "Delete"
        ) {
            guard let id = pendingDeleteID else { return }
            Task {
                try? await container.managePlan.deletePlan(id: id)
                pendingDeleteID = nil
                onSaved()
                dismiss()
            }
        }
        .task { await loadDraft() }
    }

    // MARK: - 草稿加载 / 保存

    private func loadDraft() async {
        // 幂等：草稿已在 init（新建）或上一次加载（编辑）就位就不再重建。
        // push 动作编辑页再 pop 回来时若 .task 被重新触发，绝不能用空/旧草稿覆盖用户已输入的内容。
        guard draft == nil else { return }

        if isNew {
            // 新建：空计划草稿，保存时回退名用「新建计划」。
            originalName = String(localized: "New plan")
            let emptyDraft = PlanDraft(plan: Plan(name: ""))
            draft = emptyDraft
            initialDraft = emptyDraft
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
            let loaded = PlanDraft(plan: plan)
            draft = loaded
            initialDraft = loaded
        }
    }

    /// 是否有尚未保存的修改：与进入页面时的草稿快照逐项比较。
    /// 方案级提醒文本按落盘口径归一化（nil 与空串/纯空白等价），避免输入后清空仍误判为有修改。
    private var hasUnsavedChanges: Bool {
        guard let draft, let initialDraft else { return false }
        return draft.name != initialDraft.name
            || Self.normalizedReminderText(draft.reminderText) != Self.normalizedReminderText(initialDraft.reminderText)
            || draft.actions != initialDraft.actions
    }

    private static func normalizedReminderText(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
            ActionEditorView(
                action: action,
                plan: plan,
                container: container,
                needsOwnNavigationStack: false
            ) { trigger, reminders in
                self.draft?.apply(action: trigger, reminders: reminders)
            }
        }
    }

    private func actionRow(_ action: ActionInstance, draft: PlanDraft) -> some View {
        let hasReminder = draft.hasReminder(for: action.id)
        // 用 Button 而非 onTapGesture：整行系统原生按压反馈；
        // 外层 swipeActions / onMove 不受影响。
        return Button {
            actionRoute = .edit(action.id)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.name)
                    Text(Self.timeText(action))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // 三个固定宽度槽位：铃铛 / 启用 / 拖拽，同类图标跨行严格对齐同一竖列。
                // 铃铛槽位无提醒时留空但仍占位，避免启用图标左移错位。
                HStack(spacing: 10) {
                    Group {
                        if hasReminder {
                            Image(systemName: "bell")
                                .foregroundStyle(.secondary) // 和小字同色，跟随主题。
                                .accessibilityLabel(Text(String(localized: "Reminder")))
                        }
                    }
                    .font(.caption)
                    .frame(width: 16, height: 20, alignment: .center)

                    // 启用状态：每行始终显示（实心=启用、空心=停用）。
                    // 刻意不用勾，避免与主页「已完成」绿勾混淆。
                    Image(systemName: action.isEnabled ? "switch.2.fill" : "switch.2")
                        .font(.caption)
                        .foregroundStyle(action.isEnabled ? Color.green : Color.secondary)
                        .accessibilityLabel(Text(action.isEnabled
                            ? String(localized: "Enabled")
                            : String(localized: "Disabled")))
                        .frame(width: 16, height: 20, alignment: .center)

                    // 拖拽图标：提示可长按调整顺序（拖动由系统 .onMove 提供）。
                    Image(systemName: "line.3.horizontal")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                        .frame(width: 16, height: 20, alignment: .center)
                }
            }
            // 动作名跟随主题（浅黑/深白）；小字 .secondary、
            // 铃铛/开关/拖拽图标在内部各自覆盖。
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        // .plain 去掉系统 List 按钮的蓝色 tint，让上面的语义色生效。
        .buttonStyle(.plain)
    }

    /// 第二行只显示有效时段：无时段=全天；星期为空=每天；一次性动作显示「不重复」。
    private static func timeText(_ action: ActionInstance) -> String {
        let scheduleText: String
        if action.isOneTime {
            scheduleText = String(localized: "No repeat")
        } else {
            scheduleText = weekdayText(action.config.weekdays)
        }
        guard let window = action.config.window else {
            return action.isOneTime
                ? "\(String(localized: "All day")) · \(scheduleText)"
                : String(localized: "All day")
        }
        return "\(window.displayText) · \(scheduleText)"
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
