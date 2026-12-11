import SwiftUI

/// 列表行通用按压反馈：按下时显示浅色圆角底，让用户明确知道当前按的是哪一行。
/// 主页计划名、主页动作行、计划设置页动作行共用，保证三处手感一致。
struct RowPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(configuration.isPressed ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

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
            // 底部悬浮 tab 会盖住内容，留出滚动空间；内联标题下再加一点顶部间距。
            .contentMargins(.bottom, 92, for: .scrollContent)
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
            Button {
                editorTarget = .new
            } label: {
                Image(systemName: "plus")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.accentColor, in: Circle())
            }
            .accessibilityLabel(Text(String(localized: "New plan")))
            .buttonStyle(.plain)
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
                .contentShape(Rectangle())
            }
            .buttonStyle(RowPressButtonStyle())
            .accessibilityLabel(Text(viewModel.snapshot.plan?.name ?? ""))
            .accessibilityHint(Text(String(localized: "Plan settings")))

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
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressButtonStyle())
    }

    // MARK: - 操作块

    private var actionBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 两个按钮严格等宽：自定义 capsule 背景 + frame(maxWidth:.infinity) 各占一半。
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
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isBusy || viewModel.snapshot.plan == nil)
                .opacity(viewModel.snapshot.plan == nil ? 0.5 : 1)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(String(localized: "Record this time")))

                Button {
                    showClearConfirm = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle")
                        Text(String(localized: "Clear records"))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(Color.red.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isBusy || viewModel.snapshot.plan == nil)
                .opacity(viewModel.snapshot.plan == nil ? 0.5 : 1)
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
