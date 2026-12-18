import SwiftUI
import RyUI

/// 足印 tab：默认显示当月整月日历，点日期看当日详细执行记录。
/// 点标题展开年月浮层任选年月；数字下圆点只表示已发生的事实：绿=全部完成、橙=部分完成、无点=无打卡记录。
/// 未来/未打卡的计划不在日历里显示圆点。
struct CalendarView: View {
    private let container: AppContainer
    @State private var monthAnchor = Date()
    @State private var selectedDate = Date()
    /// 年月选择：点标题展开，切年 + 选月后跳到该月。
    @State private var showYearMonthPicker = false
    @State private var pickerYear = Calendar.current.component(.year, from: Date())
    /// 浮层内界面：false=选月（12 个月胶囊），true=选年（12 个年份胶囊）。
    @State private var showYearPicker = false
    /// 年界面翻页偏移：0 时 pickerYear 固定在最后一格，每翻一次 ±12 年。
    @State private var yearPageOffset = 0
    @State private var records: [ExecutionRecord] = []
    @State private var dayStates: [String: DayState] = [:]
    /// 现存方案 ID；记录的 planID 不在其中即来自已删除方案。
    @State private var existingPlanIDs: Set<String> = []
    /// 所选日期的当日感受（当前启用计划的这一条，一天最多一份）。
    @State private var feeling: DailyFeeling?
    /// 当前启用方案 ID / 名称：当日感受页读写与副标题展示用，与计划页口径一致。
    @State private var activePlanID = ""
    @State private var activePlanName = ""
    /// 所选日期里已记过感受的动作键（"planID|actionID"），驱动历史动作行图标空心/实心。
    @State private var recordedFeelingKeys: Set<String> = []
    /// 感受编辑页呈现目标：nil=不呈现。当日入口用 .day，历史动作行用 .action。
    @State private var feelingTarget: FeelingEditorTarget?
    /// 右上角「清空足印」确认弹窗。
    @State private var showClearConfirmation = false

    enum DayState: Equatable {
        /// 日历只呈现已发生事实：full=全部完成(绿)、partial=部分完成(橙)、
        /// feeling=当天只有感受记录(取当天感受色)、none=无打卡无感受(不显示点)。
        case none, partial, full
        case feeling(hex: String)

        var label: String {
            switch self {
            case .full: return String(localized: "All done")
            case .partial: return String(localized: "Partially done")
            case .feeling: return String(localized: "Has feeling record")
            case .none: return String(localized: "No check-in")
            }
        }
    }

    /// 当日记录按「计划」分组：id 用 planID，展示用当时的 planName 快照。
    private struct PlanGroup: Identifiable {
        let id: String
        let name: String
        let isDeleted: Bool
        let records: [ExecutionRecord]

        /// 计划下再按动作分组：id 用 actionID，展示用当时的 actionName 快照。
        var actions: [ActionGroup] {
            var groups: [String: (name: String, records: [ExecutionRecord])] = [:]
            var order: [String] = []
            for record in records {
                if groups[record.actionID] == nil {
                    groups[record.actionID] = (record.actionName, [])
                    order.append(record.actionID)
                }
                groups[record.actionID]?.records.append(record)
            }
            return order.compactMap { id in
                guard let group = groups[id] else { return nil }
                let name = group.name.isEmpty ? String(localized: "Name not recorded") : group.name
                return ActionGroup(id: id, name: name, records: group.records)
            }
        }
    }

    private struct ActionGroup: Identifiable {
        let id: String
        let name: String
        let records: [ExecutionRecord]
    }

    init(container: AppContainer) {
        self.container = container
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    monthHeader
                    calendarGrid
                    legend
                }
                dayDetail
            }
            // 系统原生 tab 自动管理底部安全区，无需手动留出悬浮 tab 空间。
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(String(localized: "My Footprints"))
                        .font(.headline)
                        // 按内容宽度自适应，避免被 toolbar 压缩成原来「历史」2 字的宽度。
                        .fixedSize()
                        // 与主页「我的计划」Menu 的按钮内边距对齐，两个标题左边缘一致。
                        .padding(.horizontal, 8)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // 系统原生工具栏按钮：与计划页右上角 plus 一致的系统玻璃底，
                    // 图标随主题渲染，不自绘。点击弹系统确认框。
                    Button {
                        showClearConfirmation = true
                    } label: {
                        Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    }
                    .accessibilityLabel(Text(String(localized: "Clear footprints")))
                }
            }
            .task { await reloadStates() }
            .task { await reloadRecords() }
            // 切回足印 tab 时刷新当前启用方案及该计划当日感受：方案切换不发 .planDidChange。
            .onAppear {
                Task {
                    await reloadActivePlanName()
                    await reloadFeeling()
                }
            }
            .onChange(of: monthAnchor) { _, _ in Task { await reloadStates() } }
            .onChange(of: selectedDate) { _, _ in Task { await reloadRecords() } }
            // 清空足印：统一确认弹窗（系统原生 .alert），确认后整体重置并刷新当前选中日。
            .confirmAlert(
                "Clear footprints",
                isPresented: $showClearConfirmation,
                message: "Clear all footprint records?",
                confirmTitle: "Clear"
            ) {
                Task { await clearAll() }
            }
            // 感受编辑页 push：底部「当日感受」入口与历史动作行「当下感受」入口共用。
            .navigationDestination(item: $feelingTarget) { target in
                FeelingEditorView(container: container, target: target)
            }
            // 保存或清除感受、方案/动作启用态变化后：刷新当前选中日明细、摘要、日历状态点
            // （已停用/过期动作的记录不进入历史，日历状态点同步按过滤后的记录重算）。
            .onReceive(NotificationCenter.default.publisher(for: .planDidChange)) { _ in
                Task {
                    await reloadRecords()
                    await reloadStates()
                }
            }
            // 点浮层外任意位置关闭：透明遮罩垫在浮层下，只拦截浮层外的点击，
            // 模拟系统 Menu「点外部自动收起」的行为。随浮层一起淡入淡出。
            .overlay(alignment: .top) {
                // 用常驻 Group 包住 if，animation 挂 Group 上：作用域仅限遮罩自身。
                // 绝不能把动画挂到 body 根视图——那样点选月份时 monthAnchor/selectedDate
                // 同步变化引起的日历数字重绘会被卷进淡入淡出事务，导致数字"闪一下"。
                Group {
                    if showYearMonthPicker {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .ignoresSafeArea()
                            .onTapGesture { showYearMonthPicker = false }
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: showYearMonthPicker)
            }
            // 浮层在遮罩之上（后绘制），锚在月份标题下方；淡入淡出出现/消失。
            .overlay(alignment: .top) {
                Group {
                    if showYearMonthPicker {
                        yearMonthPicker
                            // 卡片整体吸收点击（含胶囊间隙、卡片背景空白），避免穿透到
                            // 下层遮罩误关闭；年份/月份/翻页按钮照常响应，选月才主动收起。
                            // contentShape 放在 padding 之前，热区只覆盖卡片本身，
                            // 四周留白仍落到遮罩上、点外部可关闭。
                            .contentShape(Rectangle())
                            .onTapGesture { }
                            .padding(.horizontal, 32)
                            .padding(.top, 96)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: showYearMonthPicker)
            }
        }
    }

    // MARK: - 月份与日历

    private var monthHeader: some View {
        // 只切状态、不包 withAnimation——动画由浮层父视图的 .animation(value:) 驱动，
        // 避免把整表布局卷进动画事务导致抖动。
        Button {
            pickerYear = Calendar.current.component(.year, from: monthAnchor)
            yearPageOffset = 0
            showYearPicker = false
            showYearMonthPicker.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(monthAnchor.formatted(.dateTime.year().month()))
                    .font(.title2.weight(.semibold))
                Image(systemName: showYearMonthPicker ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(monthAnchor.formatted(.dateTime.year().month())))
        .accessibilityHint(Text(String(localized: "Choose year and month")))
    }

    /// 年月选择浮层：外层只负责玻璃材质与淡入淡出，内容按 showYearPicker 在选月/选年界面间切换。
    private var yearMonthPicker: some View {
        Group {
            if showYearPicker {
                yearPickerContent
            } else {
                monthPickerContent
            }
        }
        .padding(12)
        // iOS 26 原生 Liquid Glass：与系统菜单同款材质，自动跟随深浅主题。
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
    }

    /// 选月界面：`< 年份 >` 切年（±1）+ 4×3 月份胶囊；点标题年份进入选年界面。
    private var monthPickerContent: some View {
        VStack(spacing: 12) {
            HStack {
                Button {
                    if pickerYear > 1900 { pickerYear -= 1 }
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .disabled(pickerYear <= 1900)
                Spacer()
                // 点年份切到选年界面：只切界面，不改 pickerYear / monthAnchor。
                Button {
                    showYearPicker = true
                } label: {
                    Text(String(pickerYear))
                        .font(.headline)
                }
                Spacer()
                Button {
                    if pickerYear < 2100 { pickerYear += 1 }
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .disabled(pickerYear >= 2100)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(1...12, id: \.self) { month in
                    let isCurrent = month == Calendar.current.component(.month, from: monthAnchor)
                        && pickerYear == Calendar.current.component(.year, from: monthAnchor)
                    pickerCapsule(
                        text: shortMonthName(month),
                        isCurrent: isCurrent,
                        label: "\(pickerYear) \(shortMonthName(month))"
                    ) {
                        selectYearMonth(year: pickerYear, month: month)
                    }
                }
            }
        }
    }

    /// 选年界面：顶部显示本页年份范围，`<`/`>` 每次翻 12 年（限 1900–2100）；
    /// pickerYear（当前查看的年）固定在本页最后一格、黑底高亮，翻到别页则本页无高亮。
    /// 点某年回到选月界面（顶部变该年），点月才真正跳转并收起浮层。
    private var yearPickerContent: some View {
        // 本页最后一格 = pickerYear + 偏移×12；往前排 11 个年凑满 12 格。
        let pageEnd = pickerYear + yearPageOffset * 12
        let yearRange = (pageEnd - 11)...pageEnd
        // 翻页边界：下一页若越过 1900 / 2100 就停用箭头。
        let canGoOlder = (pageEnd - 11) - 12 >= 1900
        let canGoNewer = pageEnd + 12 <= 2100
        return VStack(spacing: 12) {
            HStack {
                Button {
                    if canGoOlder { yearPageOffset -= 1 }
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .disabled(!canGoOlder)
                Spacer()
                // 显式 String 转换，避免年份被本地化成 2,015 这种带千分位逗号的形式。
                Text(String(pageEnd - 11) + " ~ " + String(pageEnd))
                    .font(.headline)
                    .monospacedDigit()
                Spacer()
                Button {
                    if canGoNewer { yearPageOffset += 1 }
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .disabled(!canGoNewer)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(Array(yearRange), id: \.self) { year in
                    pickerCapsule(
                        text: String(year),
                        isCurrent: year == pickerYear,
                        label: String(year)
                    ) {
                        // 选年只回到选月界面、更新 pickerYear；不改 monthAnchor，
                        // 等用户在月界面点月时才跳转日历并收起浮层。
                        pickerYear = year
                        yearPageOffset = 0
                        showYearPicker = false
                    }
                }
            }
        }
    }

    /// 选月/选年共用的胶囊按钮：当前项黑底白字，其余灰底主色字（均跟随系统主题）。
    /// 胶囊两侧各内缩 4pt、按钮热区仍是整格，不影响点击。
    private func pickerCapsule(
        text: String,
        isCurrent: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(
                    Capsule()
                        .fill(isCurrent ? Color.primary : Color.secondary.opacity(0.15))
                        .padding(.horizontal, 4)
                )
                .foregroundStyle(isCurrent ? Color(uiColor: .systemBackground) : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private func selectYearMonth(year: Int, month: Int) {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        guard let date = Calendar.current.date(from: components) else { return }
        monthAnchor = date
        selectedDate = date
        showYearMonthPicker = false
    }

    private var calendarGrid: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(Array(weekdayHeaders.enumerated()), id: \.offset) { _, title in
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7),
                spacing: 4
            ) {
                ForEach(Array(monthDays.enumerated()), id: \.offset) { _, date in
                    dayCell(date)
                }
            }
        }
    }

    @ViewBuilder
    private func dayCell(_ date: Date?) -> some View {
        if let date {
            let state = dayStates[date.dayKey(calendar: .current)] ?? .none
            let isSelected = Calendar.current.isDate(date, inSameDayAs: selectedDate)
            let isToday = Calendar.current.isDateInToday(date)
            Button {
                selectedDate = date
            } label: {
                VStack(spacing: 2) {
                    // 数字外套竖向小胶囊：选中=实心主色/今天=浅灰/普通=透明（占位保持对齐）。
                    Text("\(Calendar.current.component(.day, from: date))")
                        .font(.subheadline)
                        .frame(width: 28, height: 32)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.primary : (isToday ? Color.secondary.opacity(0.18) : Color.clear))
                        )
                    // 圆点只表示已发生事实：全完成绿/部分完成橙/仅有感受=感受色/无记录透明占位。
                    // 今天不画打卡完成度点（状态看计划页），但有感受仍显示感受色点。
                    Circle()
                        .fill(dotColor(for: state))
                        .frame(width: 4, height: 4)
                }
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : Color.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(date.formatted(date: .long, time: .omitted)), \(state.label)"))
        } else {
            Color.clear.frame(minHeight: 40)
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(.full, String(localized: "All done"))
            legendItem(.partial, String(localized: "Partially done"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ state: DayState, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dotColor(for: state))
                .frame(width: 5, height: 5)
            Text(text)
        }
    }

    /// 当天不入足印：选今天时不显示打卡明细（状态看计划页），但「当下感受」独立保留，随时可增删。
    private var isTodaySelected: Bool {
        Calendar.current.isDateInToday(selectedDate)
    }

    @ViewBuilder
    private var dayDetail: some View {
        Section {
            Text(selectedDate.formatted(date: .long, time: .omitted))
                .font(.headline)
            if isTodaySelected {
                Text(String(localized: "Today's status is shown on the Plans page."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        if !isTodaySelected {
            pastRecordsSections
        }

        // 感受不受「当天不入足印」限制：任何一天都可记录、编辑、删除。
        Section {
            feelingSummary
            recordFeelingButton
        }
    }

    @ViewBuilder
    private var pastRecordsSections: some View {
        Section {
            if planGroups.isEmpty {
                Text(String(localized: "No records on this day."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        ForEach(planGroups) { group in
            Section {
                ForEach(group.actions) { action in
                    actionRow(
                        action,
                        planID: group.id,
                        planName: group.name,
                        isDeleted: group.isDeleted,
                        hasFeeling: recordedFeelingKeys.contains(
                            ActionFeelingKey.make(planID: group.id, actionID: action.id)
                        )
                    )
                }
            } header: {
                HStack(spacing: 6) {
                    Text(group.name)
                    if group.isDeleted {
                        Text(String(localized: "Deleted plan"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
    }

    /// 每条记录压成「第几次/打卡时间」，多条用逗号分隔；直接在足印页呈现有价值的时点。
    /// 最右加感受图标：记录该历史动作那一天的「当下感受」，按 planID+actionID+dayKey 定位。
    private func actionRow(
        _ action: ActionGroup,
        planID: String,
        planName: String,
        isDeleted: Bool,
        hasFeeling: Bool
    ) -> some View {
        let summary = action.records.enumerated().compactMap { index, record -> String? in
            let text = recordSummary(record, index: index)
            return text.isEmpty ? nil : text
        }
        .joined(separator: ", ")

        return HStack(spacing: 6) {
            Image("DoneCheckmark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundStyle(isDeleted ? Color.secondary : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.name)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel(Text("\(action.name), \(summary)\(isDeleted ? ", " + String(localized: "Deleted plan") : "")"))
            Spacer(minLength: 0)
            // 该历史动作那天的当下感受：40pt 热区，空心/实心按是否已记录，与文字区拉开间距。
            Button {
                feelingTarget = .action(
                    dayKey: selectedDate.dayKey(calendar: .current),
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
        }
    }

    /// 单条记录的小字：打卡=「第N次/HH:mm」（N 取当日轮次，缺失则用组内序号）；
    /// 计数=「+N/HH:mm」；提醒不落这一行。时间用系统 shortened，与计划页同源。
    private func recordSummary(_ record: ExecutionRecord, index: Int) -> String {
        let time = record.timestamp.formatted(date: .omitted, time: .shortened)
        switch record.kind {
        case .checkIn:
            return String(localized: "round \(record.sequence ?? index + 1) at \(time)")
        case .counter:
            return String(localized: "+ \(record.delta ?? 0) at \(time)")
        case .reminder:
            return ""
        }
    }

    /// 当天已有感受时显示摘要：情绪色小圆点 + 档位词 + 文本（可换行完整显示，文本本身已是灰色小字，不再加前缀）。
    @ViewBuilder
    private var feelingSummary: some View {
        if let feeling {
            let hex = MoodPalette.interpolatedHex(at: feeling.moodValue)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 10, height: 10)
                Text(LocalizedStringKey(MoodBand(moodValue: feeling.moodValue).localizationKey))
                if !feeling.text.isEmpty {
                    Text(feeling.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
        }
    }

    /// 通栏系统默认按钮，点开 push 当日感受页；颜色由系统按主题渲染，不写死。
    /// 文案明确为「当日感受」，与动作行的「当下感受」区分。
    private var recordFeelingButton: some View {
        Button {
            feelingTarget = .day(
                dayKey: selectedDate.dayKey(calendar: .current),
                planID: activePlanID,
                planName: activePlanName
            )
        } label: {
            let key = feeling == nil ? "Record today's feeling" : "Edit today's feeling"
            Text(LocalizedStringKey(key))
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.top, 4)
    }

    // MARK: - 数据

    /// 日历某天状态点的唯一决策入口（便于测试、杜绝双点/优先级回归）：
    /// - 今天：不画打卡完成度点（当天状态看计划页）；感受是独立事实，有感受仍显示感受色点。
    /// - 过去有打卡记录：只按完成度 full/partial；即便当天也有感受，也不用感受色覆盖。
    /// - 无打卡记录（含今天）：有感受才显示感受色点，颜色由 moodValue 插值得到。
    static func dotState(records: [ExecutionRecord], feeling: DailyFeeling?, isToday: Bool) -> DayState {
        // 今天不画打卡完成度点（状态看计划页）；过去日照当天快照判定，不读当前配置、历史不随编辑变化。
        if !isToday && !records.isEmpty {
            switch ExecutionRecord.dayCompletion(from: records) {
            case .full: return .full
            case .partial: return .partial
            case .none: return .none  // 有记录但无快照可判定：不借感受色顶替足印
            }
        }
        // 感受是独立事实：只要没有足印完成度点占位，有感受就显示感受色点（今天同样适用）。
        if let feeling {
            return .feeling(hex: MoodPalette.interpolatedHex(at: feeling.moodValue))
        }
        return .none
    }

    private func reloadStates() async {
        let all = (try? await container.recordRepo.allRecords()) ?? []
        let plans = (try? await container.planRepo.loadAll()) ?? []
        let feelings = (try? await container.feelingRepo.allFeelings()) ?? []
        let todayKey = Date().dayKey(calendar: .current)
        // 已停用 / 过期动作的记录不进入历史（日历状态点与明细同一口径）。
        let visible = ExecutionRecord.visibleInHistory(all, plans: plans, todayKey: todayKey)

        let recordsByKey = Dictionary(grouping: visible, by: \.dayKey)
        let feelingsByDay = Dictionary(grouping: feelings, by: \.dayKey)
        let activeID = try? await container.activeStore.loadID()
        let allKeys = Set(recordsByKey.keys).union(feelingsByDay.keys)

        var result: [String: DayState] = [:]
        for key in allKeys {
            // 同一天多个计划都有当日感受时：当前启用计划优先，否则取最近更新的那条。
            let dayFeelings = feelingsByDay[key] ?? []
            let chosenFeeling = dayFeelings.first { $0.planID == activeID }
                ?? dayFeelings.max { $0.updatedAt < $1.updatedAt }
            let state = Self.dotState(
                records: recordsByKey[key] ?? [],
                feeling: chosenFeeling,
                isToday: key == todayKey
            )
            if state != .none { result[key] = state }
        }

        dayStates = result
    }

    /// 清空足印：整体重置后清掉本地选中态，再重新加载日历与详情。
    private func clearAll() async {
        try? await container.clearEverything.execute()
        feelingTarget = nil
        feeling = nil
        await reloadStates()
        await reloadRecords()
    }

    private func reloadRecords() async {
        let dayKey = selectedDate.dayKey(calendar: .current)
        async let dayRecords = container.recordRepo.records(on: dayKey)
        async let plans = container.planRepo.loadAll()
        let rawRecords = (try? await dayRecords) ?? []
        let loadedPlans = (try? await plans) ?? []
        existingPlanIDs = Set(loadedPlans.map(\.id))
        let todayKey = Date().dayKey(calendar: .current)
        // 已停用 / 过期动作不在历史里展示（与日历状态点、今日计划页同口径）。
        records = ExecutionRecord.visibleInHistory(rawRecords, plans: loadedPlans, todayKey: todayKey)
        await reloadActivePlanName(from: loadedPlans)
        await reloadFeeling()
        await reloadActionFeelingKeys()
    }

    /// 当前启用方案 ID / 名称：与计划页同一口径（activeStore 指向的方案，缺失时回退第一个）。
    private func reloadActivePlanName(from loadedPlans: [Plan]? = nil) async {
        var plans = loadedPlans ?? []
        if loadedPlans == nil {
            plans = (try? await container.planRepo.loadAll()) ?? []
        }
        let activeID = (try? await container.activeStore.loadID()) ?? ""
        let target = plans.first { $0.id == activeID } ?? plans.first
        activePlanID = target?.id ?? ""
        activePlanName = target?.name ?? ""
    }

    private func reloadFeeling() async {
        guard !activePlanID.isEmpty else {
            feeling = nil
            return
        }
        feeling = try? await container.feelingRepo.feeling(
            on: selectedDate.dayKey(calendar: .current),
            planID: activePlanID
        )
    }

    private func reloadActionFeelingKeys() async {
        recordedFeelingKeys = (try? await container.feelingRepo.actionFeelingKeys(
            on: selectedDate.dayKey(calendar: .current)
        )) ?? []
    }

    // MARK: - 辅助

    /// 当日记录按计划分组，保持记录出现顺序；展示用执行时的 planName 快照。
    private var planGroups: [PlanGroup] {
        var groups: [String: (name: String, records: [ExecutionRecord])] = [:]
        var order: [String] = []
        for record in records {
            if groups[record.planID] == nil {
                groups[record.planID] = (record.planName, [])
                order.append(record.planID)
            }
            groups[record.planID]?.records.append(record)
        }
        return order.compactMap { id in
            guard let group = groups[id] else { return nil }
            // 组名取当天最后一条带名字的记录快照。
            // 旧数据迁移时 planName 是占位符、排在最前；重新打卡会写入真实 plan.name，
            // 取最新有效值让打卡后的名字即时可见，且不改动历史记录本身（事实层保持不可变）。
            let recordedName = group.records.last { !$0.planName.isEmpty }?.planName ?? ""
            let name = recordedName.isEmpty ? String(localized: "Name not recorded") : recordedName
            return PlanGroup(
                id: id,
                name: name,
                isDeleted: !existingPlanIDs.contains(id),
                records: group.records
            )
        }
    }

    private var weekdayHeaders: [String] {
        let symbols = Calendar.current.shortWeekdaySymbols
        let mondayFirst = [1, 2, 3, 4, 5, 6, 0]
        return mondayFirst.map { symbols[$0] }
    }

    private var monthDays: [Date?] {
        let cal = Calendar.current
        guard let first = cal.date(from: cal.dateComponents([.year, .month], from: monthAnchor)),
              let dayRange = cal.range(of: .day, in: .month, for: first) else { return [] }
        let weekday = cal.component(.weekday, from: first) // 1 = Sunday
        let leading = (weekday + 5) % 7
        // 只生成当月实际占到的行数（4~6 行），不再固定 42 格。
        // 固定 6 行时，像 12 月这种只占 5 行的月份，末尾整行空格仍占 40pt，
        // 就是日历下方那块多余空白。
        let rows = Int(ceil(Double(leading + dayRange.count) / 7))
        var days: [Date?] = []
        for offset in 0..<(rows * 7) {
            guard let date = cal.date(byAdding: .day, value: offset - leading, to: first) else { continue }
            days.append(cal.component(.month, from: date) == cal.component(.month, from: first) ? date : nil)
        }
        return days
    }

    private func dotColor(for state: DayState) -> Color {
        switch state {
        case .full: return .green
        case .partial: return .orange
        case .feeling(let hex): return Color(hex: hex)
        case .none: return Color.clear
        }
    }

    private func shortMonthName(_ month: Int) -> String {
        Calendar.current.shortMonthSymbols[month - 1]
    }
}
