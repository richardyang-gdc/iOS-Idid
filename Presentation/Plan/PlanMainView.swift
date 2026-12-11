import SwiftUI

/// 「计划设置」sheet 的呈现目标。用单一 Identifiable 值直接驱动 sheet，
/// 避免 showPlanEditor + editorIsNew 两个状态在同一点击中赋值时闭包读到旧值。
private enum EditorTarget: Identifiable {
    case new
    case edit(planID: String?)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let planID): return "edit-\(planID ?? "")"
        }
    }

    var isNew: Bool {
        if case .new = self { return true }
        return false
    }

    var planID: String? {
        if case .edit(let planID) = self { return planID }
        return nil
    }
}

/// 方案 tab：只显示当前启用方案。标题固定「我的计划」，点标题切换方案；
/// 卡片方案名进「方案设置」草稿编辑，动作名进动作编辑；动作右侧绿勾表示当日已完成。
struct PlanMainView: View {
    @StateObject private var viewModel: PlanViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showClearConfirm = false
    /// 单一数据源：nil=不呈现；.new=新建空计划；.edit=编辑指定计划。
    @State private var editorTarget: EditorTarget?
    @State private var editingAction: ActionInstance?

    private let container: AppContainer

    init(viewModel: PlanViewModel, container: AppContainer) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.container = container
    }

    var body: some View {
        NavigationStack {
            List {
                if viewModel.snapshot.plan != nil {
                    Section {
                        planInfoBlock
                    }
                    Section {
                        actionBlock
                    }
                } else {
                    Section {
                        emptyCard
                    }
                }
            }
            // 系统原生 tab 自动管理底部安全区，无需手动留出悬浮 tab 空间。
            .navigationBarTitleDisplayMode(.inline)
            // 隐藏导航栏材质背景，让标题按钮悬浮在浅灰内容上（健康 App 风格）。
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { toolbarContent }
            .task { await viewModel.reload() }
            .refreshable { await viewModel.reload() }
            .onReceive(NotificationCenter.default.publisher(for: .planDidChange)) { _ in
                Task { await viewModel.reload() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await viewModel.reload() } }
            }
            .alert(String(localized: "Clear records"), isPresented: $showClearConfirm) {
                Button(String(localized: "Cancel"), role: .cancel) { showClearConfirm = false }
                Button(String(localized: "Clear records"), role: .destructive) {
                    Task { await viewModel.clearRecords() }
                }
            } message: {
                Text(String(localized: "Clear all records for today across all plans?"))
            }
            .sheet(item: $editorTarget) { target in
                PlanEditorView(
                    container: container,
                    initialPlanID: target.planID,
                    isNew: target.isNew
                ) {
                    Task { await viewModel.reload() }
                }
            }
            .sheet(item: $editingAction) { action in
                if let plan = viewModel.snapshot.plan {
                    ActionEditorView(action: action, plan: plan, container: container) { trigger, reminders in
                        Task { await applyAction(trigger, reminders: reminders, to: plan) }
                    }
                }
            }
        }
    }

    // MARK: - 工具栏：标题菜单靠左切换方案 + 新建按钮靠右

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                ForEach(viewModel.snapshot.allPlans) { plan in
                    Button {
                        Task { await viewModel.activatePlan(id: plan.id) }
                    } label: {
                        HStack {
                            Text(plan.name)
                            if plan.id == viewModel.snapshot.plan?.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(String(localized: "My plan"))
                        .font(.headline)
                    Image(systemName: "chevron.down")
                        .font(.caption)
                }
                .foregroundStyle(.primary)
            }
            .accessibilityLabel(Text(String(localized: "My plan")))
            // 去掉 toolbar 默认的玻璃胶囊底，标题悬浮在内容上。
            .buttonStyle(.plain)
        }

        ToolbarItem(placement: .topBarTrailing) {
            // 系统原生工具栏按钮：只放普通图标，系统自动渲染圆形玻璃底+细边框，
            // 图标颜色跟随主题。不加 .plain（会去掉系统底），不用 circle.fill（会双层圆）。
            Button {
                editorTarget = .new
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(Text(String(localized: "New plan")))
        }
    }

    // MARK: - 方案卡片

    private var planInfoBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 计划名可点，进入「计划设置」草稿编辑（编辑当前计划）。
            Button {
                editorTarget = .edit(planID: viewModel.snapshot.plan?.id)
            } label: {
                HStack(spacing: 4) {
                    Text(viewModel.snapshot.plan?.name ?? "")
                        .font(.title3.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                // 显式语义色覆盖系统 Button 的蓝色 tint：大字跟随主题（浅黑/深白），
                // 小字 .secondary 在内部覆盖为灰。不写死颜色。
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(viewModel.snapshot.plan?.name ?? ""))
            .accessibilityHint(Text(String(localized: "Plan settings")))
            // .plain 去掉系统 List 按钮的蓝色 tint，让上面的语义色生效；
            // 系统 List 行点击仍自带高亮反馈，不是自绘按压样式。
            .buttonStyle(.plain)

            if !viewModel.snapshot.actions.isEmpty {
                Divider()
                ForEach(viewModel.snapshot.actions) { action in
                    actionRow(action)
                }
            } else {
                Text(String(localized: "No recordable actions yet."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func actionRow(_ action: PlanViewModel.ActionProgress) -> some View {
        // 整行一个 Button：点任意位置都进动作编辑，与计划设置页行为一致。
        Button {
            openAction(action.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.name)
                        .font(.headline)
                    HStack(spacing: 6) {
                        if !action.note.isEmpty { Text(action.note) }
                        Text(action.timeWindowText)
                        // 挂了至少一个提醒就显示铃铛；继承小字行的 .secondary 灰，跟随主题。
                        if action.hasReminder {
                            Image(systemName: "bell")
                                .accessibilityLabel(Text(String(localized: "Reminder")))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                if let total = action.total {
                    Text("\(action.count)/\(total)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "\(action.count) times"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if action.isDone {
                    // 手绘对勾资源（无圆环），模板渲染染绿：深色模式可见，
                    // 且保持「完成=绿」语义，与设置页的开关图标区分。
                    Image("DoneCheckmark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 14, height: 14)
                        .foregroundStyle(.green)
                        .accessibilityLabel(Text(String(localized: "Completed")))
                }
            }
            // 动作名跟随主题（浅黑/深白），小字 .secondary、计数 .secondary、
            // 对勾 .green 在内部各自覆盖。
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        // .plain 去掉系统 List 按钮的蓝色 tint，让上面的语义色生效；
        // 系统 List 行点击仍自带高亮反馈，不是自绘按压样式。
        .buttonStyle(.plain)
    }

    // MARK: - 操作块

    private var actionBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 两个按钮严格等宽：系统原生 buttonStyle，各占一半。
            // 用系统样式（不做自绘 Capsule/颜色/透明度），禁用态外观也由系统处理。
            HStack(spacing: 10) {
                Button {
                    Task { await viewModel.trigger() }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isBusy {
                            ProgressView()
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                        }
                        Text(String(localized: "Record this time"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isBusy || viewModel.snapshot.plan == nil)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(String(localized: "Record this time")))

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle")
                        Text(String(localized: "Clear records"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy || viewModel.snapshot.plan == nil)
                .frame(maxWidth: .infinity)
            }

            if let hint = viewModel.triggerHint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            if let toast = viewModel.toast {
                Text(toast)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(String(localized: "Double-tap the back or press the Action button to record silently."))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 空态

    private var emptyCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.stack.3d.up")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(String(localized: "No plan yet. Create one to get started."))
                .font(.body)
                .multilineTextAlignment(.center)
            Button(String(localized: "New plan")) {
                editorTarget = .new
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
    }

    // MARK: - 辅助

    private func openAction(_ id: String) {
        editingAction = viewModel.snapshot.plan?.actions.first { $0.id == id }
    }

    /// 主页动作编辑是独立操作：拿到编辑结果后即时落盘（复用 PlanDraft.apply 构造最终方案）。
    private func applyAction(_ trigger: ActionInstance, reminders: [ActionInstance], to plan: Plan) async {
        var draft = PlanDraft(plan: plan)
        draft.apply(action: trigger, reminders: reminders)
        let updated = draft.commit(fallbackName: plan.name)
        try? await container.managePlan.save(updated)
        await viewModel.reload()
    }
}
