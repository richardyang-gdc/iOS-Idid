import SwiftUI

/// 足印 tab：默认显示当月整月日历，点日期看当日详细执行记录。
/// 点标题展开年月浮层任选年月；数字下圆点三态：绿=全部完成、橙=部分完成、无点=未打卡。
struct CalendarView: View {
    private let container: AppContainer
    @State private var monthAnchor = Date()
    @State private var selectedDate = Date()
    /// 年月选择：点标题展开，切年 + 选月后跳到该月。
    @State private var showYearMonthPicker = false
    @State private var pickerYear = Calendar.current.component(.year, from: Date())
    @State private var records: [ExecutionRecord] = []
    @State private var selectedRecord: ExecutionRecord?
    @State private var dayStates: [String: DayState] = [:]
    /// 现存方案 ID；记录的 planID 不在其中即来自已删除方案。
    @State private var existingPlanIDs: Set<String> = []
    /// 所选日期的当日感受（一天最多一份）。
    @State private var feeling: DailyFeeling?
    @State private var showFeelingEditor = false

    enum DayState {
        /// full=全部完成(绿)、partial=部分完成(橙)、scheduled=当天有计划但未打卡(主题蓝)、none=当天无计划(不显示点)。
        case none, scheduled, partial, full

        var label: String {
            switch self {
            case .full: return String(localized: "All done")
            case .partial: return String(localized: "Partially done")
            case .scheduled: return String(localized: "No check-in")
            case .none: return String(localized: "No plan")
            }
        }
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
                Section {
                    dayDetail
                }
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
            }
            .task { await reloadStates() }
            .task { await reloadRecords() }
            .onChange(of: monthAnchor) { _, _ in Task { await reloadStates() } }
            .onChange(of: selectedDate) { _, _ in Task { await reloadRecords() } }
            .sheet(item: $selectedRecord) { record in recordDetail(record) }
            // 情绪页 push：从「记录当下感受」入口进入。
            .navigationDestination(isPresented: $showFeelingEditor) {
                FeelingEditorView(
                    container: container,
                    dayKey: selectedDate.dayKey(calendar: .current),
                    existing: feeling
                )
            }
            // 保存或清除感受后，feelingRepo 会发 .planDidChange，据此刷新摘要。
            .onReceive(NotificationCenter.default.publisher(for: .planDidChange)) { _ in
                Task { await reloadFeeling() }
            }
            // 点浮层外任意位置关闭：透明遮罩垫在浮层下，只拦截浮层外的点击，
            // 模拟系统 Menu「点外部自动收起」的行为。无动画，保持现状。
            .overlay(alignment: .top) {
                if showYearMonthPicker {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { showYearMonthPicker = false }
                }
            }
            // 浮层在遮罩之上（后绘制），锚在月份标题下方；瞬间出现消失，无动画不闪。
            .overlay(alignment: .top) {
                if showYearMonthPicker {
                    yearMonthPicker
                        .padding(.horizontal, 32)
                        .padding(.top, 96)
                }
            }
        }
    }

    // MARK: - 月份与日历

    private var monthHeader: some View {
        // 不加 withAnimation/transition——系统风格是瞬间出现消失，避免一闪一闪。
        Button {
            pickerYear = Calendar.current.component(.year, from: monthAnchor)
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

    /// 年月选择浮层：`< 年份 >` 切年 + 4×3 月份胶囊，选中月黑底白字，选中即跳转并收起。
    private var yearMonthPicker: some View {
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
                Text(String(pickerYear))
                    .font(.headline)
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
                    Button {
                        selectYearMonth(year: pickerYear, month: month)
                    } label: {
                        Text(shortMonthName(month))
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(
                                // 胶囊两侧各内缩 4pt，视觉宽度约为格子的 90%，不再拥挤；
                                // 内缩加在胶囊上，按钮热区仍是整格，不影响点击。
                                Capsule()
                                    .fill(isCurrent ? Color.primary : Color.secondary.opacity(0.15))
                                    .padding(.horizontal, 4)
                            )
                            .foregroundStyle(isCurrent ? Color(uiColor: .systemBackground) : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(pickerYear) \(shortMonthName(month))"))
                }
            }
        }
        .padding(12)
        // iOS 26 原生 Liquid Glass：与系统菜单同款材质，自动跟随深浅主题。
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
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
                    // 圆点四态：全完成绿/部分完成橙/有计划未打卡主题蓝/无计划透明占位（保持对齐）。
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
            legendItem(.scheduled, String(localized: "Planned, not checked in"))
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

    private var dayDetail: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(selectedDate.formatted(date: .long, time: .omitted))
                .font(.headline)
            if records.isEmpty {
                Text(String(localized: "No records on this day."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(records) { record in
                    let fromDeletedPlan = !existingPlanIDs.contains(record.planID)
                    Button {
                        selectedRecord = record
                    } label: {
                        HStack {
                            // 与主页「已完成」统一用手绘对勾；颜色区分来源：
                            // 绿=当前计划的打卡、灰=已删除计划的打卡（另有文字标注）。
                            Image("DoneCheckmark")
                                .renderingMode(.template)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 14, height: 14)
                                .foregroundStyle(fromDeletedPlan ? Color.secondary : Color.green)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(record.actionName)
                                    if fromDeletedPlan {
                                        Text(String(localized: "Deleted plan"))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .background(.quaternary, in: Capsule())
                                    }
                                }
                                Text(record.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(detailLabel(record))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(record.actionName), \(detailLabel(record))\(fromDeletedPlan ? ", " + String(localized: "Deleted plan") : "")"))
                }
            }

            // 当日感受摘要 + 入口（挂整天，与打卡记录分开）。
            feelingSummary
            recordFeelingButton
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    /// 通栏系统默认按钮，点开 push 情绪页；颜色由系统按主题渲染，不写死。
    private var recordFeelingButton: some View {
        Button {
            showFeelingEditor = true
        } label: {
            let key = feeling == nil ? "Record how you feel now" : "Edit how you feel"
            Text(LocalizedStringKey(key))
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.top, 4)
    }

    private func recordDetail(_ record: ExecutionRecord) -> some View {
        NavigationStack {
            List {
                Section(String(localized: "Action")) { Text(record.actionName) }
                if !existingPlanIDs.contains(record.planID) {
                    Section(String(localized: "Source")) {
                        Text(String(localized: "From a deleted plan; records are kept for reference only."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Section(String(localized: "Time")) {
                    Text(record.timestamp.formatted(date: .abbreviated, time: .standard))
                }
                Section(String(localized: "Detail")) { Text(detailLabel(record)) }
                if !record.note.isEmpty {
                    Section(String(localized: "Note")) { Text(record.note) }
                }
            }
            .navigationTitle(String(localized: "Record detail"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 与其它页一致：左上角系统 X 关闭按钮，图标颜色由系统按主题渲染，不写死颜色。
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        selectedRecord = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text(String(localized: "Cancel")))
                }
            }
        }
    }

    // MARK: - 数据

    private func reloadStates() async {
        let plans = (try? await container.planRepo.loadAll()) ?? []
        let all = (try? await container.recordRepo.allRecords()) ?? []

        // 现存方案索引：历史记录的 planID 可能属于任一方案，不再只看当前激活方案。
        let planByID = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0) })

        // 汇总「哪些星期有任务安排」：所有启用方案里启用 trigger 动作的 weekdays 并集；
        // weekdays 为空=每天。用于判定没记录的日子算 .scheduled 还是 .none。
        var scheduledWeekdays: Set<Weekday> = []
        var hasEverydayAction = false
        for plan in plans {
            for action in plan.actions where action.isEnabled && action.config.channel == .trigger {
                let weekdays = action.config.weekdays
                if weekdays.isEmpty { hasEverydayAction = true }
                else { scheduledWeekdays.formUnion(weekdays) }
            }
        }

        // 按 dayKey 分组所有方案的记录（不过滤 planID）——与当日详情口径一致。
        let grouped = Dictionary(grouping: all, by: \.dayKey)

        var result: [String: DayState] = [:]

        // 有记录的日子：按当天实际涉及的方案判定完成度（各方案用各自的动作配置）。
        for (key, dayRecords) in grouped {
            let involvedPlanIDs = Set(dayRecords.map(\.planID))
            var allPlansDone = true
            for planID in involvedPlanIDs {
                guard let plan = planByID[planID] else { continue } // 已删除方案：有记录即可，不参与完成度判定
                let finite = plan.actions.filter {
                    $0.isEnabled && $0.config.channel == .trigger && $0.config.displayTotal != nil
                }
                if finite.isEmpty { continue }
                let counters = ExecutionRecord.counters(from: dayRecords.filter { $0.planID == planID })
                if !finite.allSatisfy({ (counters[$0.id] ?? 0) >= ($0.config.displayTotal ?? 0) }) {
                    allPlansDone = false
                }
            }
            result[key] = allPlansDone ? .full : .partial
        }

        // 没记录的日子：当天有任务安排 → .scheduled(主题蓝)；否则不写入 → dayCell 默认 .none(无点)。
        let cal = Calendar.current
        for date in monthDays.compactMap({ $0 }) {
            let key = date.dayKey(calendar: cal)
            if result[key] != nil { continue }
            if hasEverydayAction {
                result[key] = .scheduled
            } else if let weekday = Weekday(calendar: cal, date: date), scheduledWeekdays.contains(weekday) {
                result[key] = .scheduled
            }
        }

        dayStates = result
    }

    private func reloadRecords() async {
        async let dayRecords = container.recordRepo.records(on: selectedDate.dayKey(calendar: .current))
        async let plans = container.planRepo.loadAll()
        records = (try? await dayRecords) ?? []
        existingPlanIDs = Set((try? await plans)?.map(\.id) ?? [])
        await reloadFeeling()
    }

    private func reloadFeeling() async {
        feeling = try? await container.feelingRepo.feeling(on: selectedDate.dayKey(calendar: .current))
    }

    // MARK: - 辅助

    private var weekdayHeaders: [String] {
        let symbols = Calendar.current.shortWeekdaySymbols
        let mondayFirst = [1, 2, 3, 4, 5, 6, 0]
        return mondayFirst.map { symbols[$0] }
    }

    private var monthDays: [Date?] {
        let cal = Calendar.current
        guard let first = cal.date(from: cal.dateComponents([.year, .month], from: monthAnchor)) else { return [] }
        let weekday = cal.component(.weekday, from: first) // 1 = Sunday
        let leading = (weekday + 5) % 7
        var days: [Date?] = []
        for offset in 0..<42 {
            guard let date = cal.date(byAdding: .day, value: offset - leading, to: first) else { continue }
            days.append(cal.component(.month, from: date) == cal.component(.month, from: first) ? date : nil)
        }
        return days
    }

    private func dotColor(for state: DayState) -> Color {
        switch state {
        case .full: return .green
        case .partial: return .orange
        case .scheduled: return Color.accentColor
        case .none: return Color.clear
        }
    }

    private func shortMonthName(_ month: Int) -> String {
        Calendar.current.shortMonthSymbols[month - 1]
    }

    private func detailLabel(_ record: ExecutionRecord) -> String {
        switch record.kind {
        case .checkIn:
            return String(localized: "round \(record.sequence ?? 0)")
        case .counter:
            return String(localized: "+\(record.delta ?? 0)")
        case .reminder:
            return ""
        }
    }
}
