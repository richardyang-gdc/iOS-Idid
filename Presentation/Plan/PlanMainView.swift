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
    /// 动作「当下感受」编辑页的呈现目标：nil=不呈现。带齐联合键与快照名。
    @State private var feelingTarget: FeelingEditorTarget?
    /// 长按已完成动作手戳：待确认清除的动作（确认弹窗前暂存 id 与名称）。
    @State private var pendingClearActionID: String?
    @State private var pendingClearActionName = ""
    @State private var showClearActionConfirm = false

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
                // 快速指南：页面最下方独立区块，单一 ⓘ 标题默认收起，
                // 内含两个可独立折叠的说明。无方案时也可见。
                Section {
                    QuickGuideView()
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
            // 动作当下感受编辑页：push 进入，离开页后感受保存/清除走 FeelingRepository。
            .navigationDestination(item: $feelingTarget) { target in
                FeelingEditorView(container: container, target: target)
            }
        }
        // 屏幕居中轻提示（HUD）：盖在导航栈之上，显示/消失由 ViewModel.toast 驱动。
        .overlay(alignment: .center) {
            toastHUD
        }
        // 长按已完成动作手戳：与足印页清空确认同一套系统确认弹窗（取消左、清除右）。
        .confirmAlert(
            "Clear action check-in record",
            isPresented: $showClearActionConfirm,
            message: clearActionConfirmMessage,
            confirmTitle: "Clear record"
        ) {
            guard let actionID = pendingClearActionID else { return }
            pendingClearActionID = nil
            Task { await viewModel.clearActionRecords(id: actionID) }
        }
    }

    /// 确认正文：清除「动作名称」的当日打卡记录？（动作名用直角括号，与感受页副标题一致）。
    private var clearActionConfirmMessage: LocalizedStringKey {
        let format = NSLocalizedString(
            "Clear today's check-in record for %@?",
            comment: "清除动作当日打卡记录确认正文"
        )
        return LocalizedStringKey(String(format: format, pendingClearActionName))
    }

    /// 长按手戳：未完成 → 强制标记完成；已完成 → 弹确认清除该动作当日打卡记录。
    private func handleStampLongPress(_ action: PlanViewModel.ActionProgress) {
        if action.isDone {
            pendingClearActionID = action.id
            pendingClearActionName = action.name
            showClearActionConfirm = true
        } else {
            Task { await viewModel.forceRecordAction(id: action.id) }
        }
    }

    // MARK: - 居中轻提示 HUD

    /// 系统玻璃胶囊 + 淡入淡出，2 秒自动消失由 ViewModel.showToast 统一计时。
    /// allowsHitTesting(false) 保证不挡底层按钮；文字跟随主题，不自绘颜色/描边/阴影。
    @ViewBuilder
    private var toastHUD: some View {
        // 常驻 ZStack 承载动画：toast 出现/消失只在此容器内走淡入淡出，
        // 不会把同时刷新的列表布局（snapshot）卷进同一个动画事务。
        ZStack {
            if let toast = viewModel.toast {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.toast)
        .allowsHitTesting(false)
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
            // 计划名可点，进入「计划设置」草稿编辑（编辑当前计划）；
            // 右侧「当日感受」图标与下方动作行的感受图标同一竖列：
            // 行结构与动作行一致（左按钮 + 40pt 图标 + 40pt 占位 + 6pt 间距），
            // 占位对应动作行最右的手戳图标宽度。
            HStack(spacing: 6) {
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

                // 当日感受入口：与足印页当日感受同源，已记录实心、未记录空心。
                Button {
                    feelingTarget = .day(
                        dayKey: Date().dayKey(calendar: .current),
                        planID: viewModel.snapshot.plan?.id ?? "",
                        planName: viewModel.snapshot.plan?.name ?? ""
                    )
                } label: {
                    ActionFeelingIcon(hasFeeling: viewModel.snapshot.hasDayFeeling)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(String(localized: viewModel.snapshot.hasDayFeeling
                    ? "Edit today's feeling"
                    : "Record today's feeling")))

                // 占位：与动作行最右侧手戳图标等宽，使感受图标纵向落在同一列。
                Color.clear
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
            }

            if !viewModel.snapshot.actions.isEmpty {
                Divider()
                ForEach(viewModel.snapshot.actions) { action in
                    let planID = viewModel.snapshot.plan?.id ?? ""
                    actionRow(
                        action,
                        planID: planID,
                        planName: viewModel.snapshot.plan?.name ?? "",
                        hasFeeling: viewModel.snapshot.recordedFeelingKeys.contains(
                            ActionFeelingKey.make(planID: planID, actionID: action.id)
                        )
                    )
                }
            } else {
                Text(String(localized: "No recordable actions yet."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func actionRow(
        _ action: PlanViewModel.ActionProgress,
        planID: String,
        planName: String,
        hasFeeling: Bool
    ) -> some View {
        // 三个并列 Button，刻意不嵌套：左侧点进动作编辑，右侧两个图标分别是
        // 「记录当下感受」（进编辑页）与「手戳一次」（只记录这一行动作）。
        // 嵌套 Button 会让内层点击手势被外层吞掉，所以拆成兄弟节点。
        HStack(spacing: 6) {
            // 左侧：进编辑（占满剩余宽度）。行为与计划设置页一致。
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

            // 右侧①：记录该动作的「当下感受」，push 进编辑页。
            // 40pt 热区贴近系统 44pt 最小触控目标，与编辑区/手戳拉开间距，降低误点。
            Button {
                feelingTarget = .action(
                    dayKey: Date().dayKey(calendar: .current),
                    planID: planID,
                    actionID: action.id,
                    planName: planName,
                    actionName: action.name
                )
            } label: {
                ActionFeelingIcon(hasFeeling: hasFeeling)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(String(localized: "Record how you feel now")))

            // 右侧②：点一下正常记录一次（受有效时段/星期限制）；
            // 长按：未完成时强制标记为已完成（跳过有效时段限制）；已完成时弹确认清除当日打卡记录。
            TapOnceIconButton(
                onTap: { Task { await viewModel.recordAction(id: action.id) } },
                onLongPress: { handleStampLongPress(action) }
            )
        }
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

/// 动作行手戳图标：单击正常记录一次，长按强制标记为已完成（补打卡，不受有效时段限制）。
/// 用互斥手势（长按优先）替代 Button，避免长按松手时同时触发单击导致重复记录。
private struct TapOnceIconButton: View {
    let onTap: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        Image(systemName: "hand.tap.fill")
            .font(.body)
            .foregroundStyle(.secondary)
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
            .gesture(
                LongPressGesture(minimumDuration: 0.5)
                    .exclusively(before: TapGesture())
                    .onEnded { value in
                        switch value {
                        case .first:
                            onLongPress()
                        case .second:
                            onTap()
                        }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(Text(String(localized: "Record once")))
            .accessibilityHint(Text(String(localized: "Long press to mark as completed")))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityAction(named: Text(String(localized: "Mark as completed"))) { onLongPress() }
    }
}
