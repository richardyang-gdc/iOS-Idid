import SwiftUI
import RyUI

/// 「计划设置」sheet 的呈现目标。用单一 Identifiable 值直接驱动 sheet，
/// 避免 showPlanEditor + editorIsNew 两个状态在同一点击中赋值时闭包读到旧值。
private enum EditorTarget: Identifiable, Hashable {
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
    /// 单一数据源：nil=不呈现；.new=新建空计划；.edit=编辑指定计划。
    @State private var editorTarget: EditorTarget?
    /// 主页动作编辑的单一导航状态源：只存 id（ActionInstance 非 Hashable），
    /// 配合 navigationDestination(item:) 消除手势返回时的重复转场。
    @State private var editingActionID: String?
    /// 设置说明展开态：默认收起，点 ⓘ 标题行展开详细方法。
    @State private var isSetupGuideExpanded = false
    /// 详情文字透明度：收起时先淡出到 0，再移除文字向上收起。
    @State private var guideContentOpacity: Double = 1
    /// 编排两段式收起的延迟任务；再次点击时取消，避免竞态。
    @State private var guideAnimationTask: Task<Void, Never>?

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
            // 计划设置页改为 push（从右向左），复用外层导航栈、隐藏 X，用系统返回。
            // 与动作编辑页同一套导航模式；EditorTarget 用 Hashable 值驱动 item。
            .navigationDestination(item: $editorTarget) { target in
                PlanEditorView(
                    container: container,
                    initialPlanID: target.planID,
                    isNew: target.isNew,
                    needsOwnNavigationStack: false
                ) {
                    Task { await viewModel.reload() }
                }
            }
            // 用 navigationDestination(item:) 而非 isPresented + 派生 binding：
            // destination 闭包只依赖传入的 actionID，不再捕获会被 pop 中途清空的 optional
            // （editingActionID 手势返回时被系统置 nil），消除手势右滑返回时导航路径重算
            // 导致的重复转场。与 PlanEditorView 里的同类修复保持一致。
            .navigationDestination(item: $editingActionID) { actionID in
                if let plan = viewModel.snapshot.plan,
                   let action = plan.actions.first(where: { $0.id == actionID }) {
                    ActionEditorView(
                        action: action,
                        plan: plan,
                        container: container,
                        needsOwnNavigationStack: false
                    ) { trigger, reminders in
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
                // 完成标记放行首：固定 14pt 槽位，未完成也占位（仅隐藏对勾），
                // 保证所有动作行的文字行首对齐。手绘对勾资源（无圆环），模板渲染为完成绿，
                // 与足印详情页同款对勾一致；用系统语义色 .green 跟随深浅主题。
                Image("DoneCheckmark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(Color.green)
                    .opacity(action.isDone ? 1 : 0)
                    .accessibilityHidden(!action.isDone)
                    .accessibilityLabel(Text(String(localized: "Completed")))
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

                HStack(spacing: 4) {
                    if let total = action.total {
                        Text("\(action.count)/\(total)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "\(action.count) times"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    // 计数后紧跟当天首末打卡时间（首/末），系统时间格式跟随地区设置。
                    // 只有一次打卡时首末相同，收敛成一个时间，避免出现 08:30/08:30。
                    if let first = action.firstRecordAt, let last = action.lastRecordAt,
                       let timeText = FeedbackTextFormatter.recordTimeText(first: first, last: last) {
                        Text("· \(timeText)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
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
                // 清除记录放左边：系统 Menu 气泡确认，点触发按钮弹菜单、点带 X 的红色项才执行。
                // 触发按钮用普通 .bordered、不指定 tint，外观随系统主题色。
                ConfirmMenu(
                    confirmTitle: "Clear today's execution records"
                ) {
                    Task { await viewModel.clearRecords() }
                } label: {
                    Text(String(localized: "Clear records"))
                        // 高度给在 label 内部，buttonStyle 才据此绘制、真正撑高按钮。
                        // 44pt = 系统 Menu 菜单项标准高度，弹出确认框时正好与按钮等高、覆盖其上。
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isBusy || viewModel.snapshot.plan == nil)
                .frame(maxWidth: .infinity)

                Button {
                    Task { await viewModel.trigger() }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isBusy {
                            ProgressView()
                        }
                        Text(String(localized: "Record this time"))
                    }
                    // 高度给在 label 内部，44pt 与确认框菜单项等高；外层 frame 无效。
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isBusy || viewModel.snapshot.plan == nil)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(String(localized: "Record this time")))
            }

            if let toast = viewModel.toast {
                Text(toast)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // ⓘ 标题行：系统 Button 切换展开态，默认收起、无 DisclosureGroup 自带的 > 箭头。
            // 与上方操作按钮拉开距离，避免误点。
            // 关键：toggle 不包 withAnimation——否则整个 cell 的布局变化（含按钮位置）
            // 都被卷进同一个动画事务，按钮会跟着抖。按钮只切状态，动画分别绑在文字的
            // 透明度和常驻容器上，按钮不进事务、位置固定。
            Button {
                toggleSetupGuide()
            } label: {
                Label(
                    String(localized: "Set up the iPhone side Action Button to record with screen off"),
                    systemImage: "info.circle"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            // 与上方按钮行拉开距离，防止误点（toast 行在时同样保持这个间距）。
            .padding(.top, 10)

            // 展开区：容器始终存在，收起动画分两拍——
            // ① guideContentOpacity 先降到 0（文字淡出，高度不变，按钮不受影响）；
            // ② 延迟后再移除 Text，容器随 .animation(value:) 向上收起（不能包 withAnimation，
            //    否则连按钮的布局一起动画）。transition 只做位移，淡出由透明度那拍负责。
            VStack(spacing: 0) {
                if isSetupGuideExpanded {
                    Text(String(localized: "How to set up silent recording:\n1. Open Settings > Action Button, swipe to Shortcut.\n2. Tap Choose a Shortcut, select IDid's Done shortcut.\n3. Then press and hold the Action Button to record one round."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .opacity(guideContentOpacity)
                        // 淡入/淡出动画挂在已存在的常驻 Beta：收起时 opacity 降 0 有动画，
                        // 展开时先置 0、插入后升 1，配合下方容器完成「下滑 + 淡入」。
                        .animation(.easeInOut(duration: 0.18), value: guideContentOpacity)
                        .transition(.move(edge: .top))
                }
            }
            .animation(.easeInOut(duration: 0.22), value: isSetupGuideExpanded)
        }
    }

    // MARK: - 空态

    private var emptyCard: some View {
        VStack(spacing: 16) {
            // 与「计划」tab 使用同一个系统符号，保持一致。
            Image(systemName: "checklist")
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

    /// 设置说明展开/收起。收起两段式：先淡出文字（高度不变），再向上收起。
    private func toggleSetupGuide() {
        // 连续点击时取消上一次尚未完成的收起编排，避免竞态。
        guideAnimationTask?.cancel()
        guideAnimationTask = nil

        if isSetupGuideExpanded {
            // 收起 ①：透明度降到 0，文字原地淡出；此时 Text 仍在、高度不变，按钮不受影响。
            // 这里只改状态，动画由 Text 上的 .animation(value: guideContentOpacity) 驱动。
            guideContentOpacity = 0
            // 收起 ②：等淡出结束再移除 Text，触发容器向上收起。
            // 同样只改状态——若用 withAnimation 包，会把 cell 布局连同按钮一起动画导致抖动，
            // 交给容器的 .animation(value: isSetupGuideExpanded) 驱动即可。
            guideAnimationTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                isSetupGuideExpanded = false
            }
        } else {
            // 展开：先以透明态插入，容器下滑展开后再淡入；淡入与收起共用 opacity 动画。
            guideContentOpacity = 0
            isSetupGuideExpanded = true
            guideAnimationTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled else { return }
                guideContentOpacity = 1
            }
        }
    }

    private func openAction(_ id: String) {
        editingActionID = id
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
