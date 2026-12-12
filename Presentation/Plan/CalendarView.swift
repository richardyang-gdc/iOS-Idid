import SwiftUI

/// 历史 tab：默认显示当月整月日历，点日期看当日详细执行记录。
/// 数字底色三态：绿=全部完成、橙=部分完成、默认=未打卡；按当前启用方案判定。
struct CalendarView: View {
    private let container: AppContainer
    @State private var monthAnchor = Date()
    @State private var selectedDate = Date()
    @State private var records: [ExecutionRecord] = []
    @State private var selectedRecord: ExecutionRecord?
    @State private var dayStates: [String: DayState] = [:]
    /// 现存方案 ID；记录的 planID 不在其中即来自已删除方案。
    @State private var existingPlanIDs: Set<String> = []
    /// 所选日期的当日感受（一天最多一份）。
    @State private var feeling: DailyFeeling?
    @State private var showFeelingEditor = false

    enum DayState {
        case none, partial, full

        var label: String {
            switch self {
            case .full: return String(localized: "All done")
            case .partial: return String(localized: "Partially done")
            case .none: return String(localized: "No check-in")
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
            // 底部悬浮 tab 会盖住内容，留出滚动空间。
            .contentMargins(.bottom, 92, for: .scrollContent)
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
        }
    }

    // MARK: - 月份与日历

    private var monthHeader: some View {
        HStack {
            Button {
                shiftMonth(by: -1)
            } label: {
                Image(systemName: "chevron.left")
            }
            Spacer()
            Text(monthAnchor.formatted(.dateTime.year().month()))
                .font(.headline)
            Spacer()
            Button {
                shiftMonth(by: 1)
            } label: {
                Image(systemName: "chevron.right")
            }
        }
        .buttonStyle(.borderless)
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
            Button {
                selectedDate = date
            } label: {
                Text("\(Calendar.current.component(.day, from: date))")
                    .font(.subheadline)
                    .foregroundStyle(state == .none ? Color.primary : Color.white)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(background(for: state), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(date.formatted(date: .long, time: .omitted)), \(state.label)"))
        } else {
            Color.clear.frame(minHeight: 34)
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(.full, String(localized: "All done"))
            legendItem(.partial, String(localized: "Partially done"))
            legendItem(.none, String(localized: "No check-in"))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ state: DayState, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text("1")
                .font(.caption2)
                .foregroundStyle(state == .none ? Color.primary : Color.white)
                .padding(.horizontal, 5)
                .background(background(for: state), in: RoundedRectangle(cornerRadius: 4))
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

    /// 当天已有感受时显示一行摘要：情绪色小圆点 + 档位词 + 文本。
    @ViewBuilder
    private var feelingSummary: some View {
        if let feeling {
            let hex = MoodPalette.interpolatedHex(at: feeling.moodValue)
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 10, height: 10)
                Text(LocalizedStringKey(MoodBand(moodValue: feeling.moodValue).localizationKey))
                if !feeling.text.isEmpty {
                    Text("· \(feeling.text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
        }
    }

    /// 通栏入口按钮，点开 push 情绪页。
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
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { selectedRecord = nil }
                }
            }
        }
    }

    // MARK: - 数据

    private func reloadStates() async {
        let plans = (try? await container.planRepo.loadAll()) ?? []
        let activeID = (try? await container.activeStore.loadID()) ?? plans.first?.id
        guard let plan = plans.first(where: { $0.id == activeID }) else {
            dayStates = [:]
            return
        }
        let triggers = plan.actions.filter { $0.isEnabled && $0.config.channel == .trigger }
        guard !triggers.isEmpty else {
            dayStates = [:]
            return
        }
        let finite = triggers.filter { $0.config.displayTotal != nil }
        let all = (try? await container.recordRepo.allRecords()) ?? []
        let grouped = Dictionary(grouping: all.filter { $0.planID == plan.id }, by: \.dayKey)

        var result: [String: DayState] = [:]
        for (key, dayRecords) in grouped {
            let counters = ExecutionRecord.counters(from: dayRecords)
            if finite.isEmpty {
                result[key] = .full
            } else {
                let done = finite.allSatisfy { action in
                    (counters[action.id] ?? 0) >= (action.config.displayTotal ?? 0)
                }
                result[key] = done ? .full : .partial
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

    private func shiftMonth(by delta: Int) {
        guard let next = Calendar.current.date(byAdding: .month, value: delta, to: monthAnchor) else { return }
        monthAnchor = next
    }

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

    private func background(for state: DayState) -> Color {
        switch state {
        case .full: return .green
        case .partial: return .orange
        case .none: return Color.clear
        }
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
