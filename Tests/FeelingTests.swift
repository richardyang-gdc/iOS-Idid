import Foundation
import UIKit
import XCTest
@testable import iOS_Idid

/// 情绪感受 + GRDB 迁移测试。每个用例用临时目录与独立 UserDefaults suite 隔离。
final class FeelingTests: XCTestCase {
    private var suiteName: String = ""
    private var dbURL: URL = URL(fileURLWithPath: "/tmp/invalid")
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "FeelingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("idid-test-\(UUID().uuidString)")
            .appendingPathComponent("idid.sqlite")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent())
        super.tearDown()
    }

    private func makeStore() throws -> GRDBStore {
        try GRDBStore(dbURL: dbURL, defaults: defaults)
    }

    private func date(_ hour: Int, day: Int = 7) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    // MARK: - 迁移

    /// 旧 JSON 不含 planName，必须能解码并回填占位，历史条数不丢。
    func testMigratesLegacyRecordsWithoutPlanName() async throws {
        let legacyJSON = """
        [{"id":"r1","planID":"p1","actionID":"a1","actionName":"A",
          "kindRaw":"checkIn","timestamp":768307200,"dayKey":"2026-12-07",
          "delta":null,"sequence":1,"note":""}]
        """
        defaults.set(legacyJSON.data(using: .utf8), forKey: "idid.records.v2")

        let store = try makeStore()
        let records = try await store.allRecords()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.planName, "Name not recorded")
        XCTAssertEqual(records.first?.actionName, "A")

        // 迁入后再写一条新记录，planName 必须是真实快照。
        let fresh = ExecutionRecord(
            planID: "p2", planName: "New plan", actionID: "a2", actionName: "B",
            kind: .checkIn, timestamp: date(9), dayKey: "2026-12-08",
            delta: nil, sequence: 1
        )
        try await store.append([fresh])
        let all = try await store.allRecords()
        XCTAssertTrue(all.contains { $0.planName == "New plan" })
    }

    /// 迁移跑两次不重复、无主键冲突。
    func testMigrationIsIdempotent() async throws {
        let legacyJSON = """
        [{"id":"r1","planID":"p1","actionID":"a1","actionName":"A",
          "kindRaw":"checkIn","timestamp":768307200,"dayKey":"2026-12-07",
          "delta":null,"sequence":1,"note":""}]
        """
        defaults.set(legacyJSON.data(using: .utf8), forKey: "idid.records.v2")

        _ = try makeStore()
        // 第二次：数据库已存在、标记也在，不应再导入。
        let storeAgain = try makeStore()
        let records = try await storeAgain.allRecords()
        XCTAssertEqual(records.count, 1)
    }

    /// 模拟迁移中途崩溃：数据库已建、但完成标记没写。下次 init 必须重试，
    /// 且靠 INSERT OR REPLACE 保持幂等，不能因文件已存在就永久跳过。
    func testMigrationRetriesWhenMarkerMissing() async throws {
        let legacyJSON = """
        [{"id":"r1","planID":"p1","actionID":"a1","actionName":"A",
          "kindRaw":"checkIn","timestamp":768307200,"dayKey":"2026-12-07",
          "delta":null,"sequence":1,"note":""}]
        """
        defaults.set(legacyJSON.data(using: .utf8), forKey: "idid.records.v2")

        _ = try makeStore()  // 首次：建表 + 迁移 + 写标记
        defaults.removeObject(forKey: "idid.db.migrated.v1")  // 模拟标记丢失（崩溃在写标记前）

        let store = try makeStore()  // 数据库文件已存在，但标记没了 → 必须重试
        let records = try await store.allRecords()
        XCTAssertEqual(records.count, 1, "重试迁移后不应丢数据，也不应因 INSERT OR REPLACE 重复")
        XCTAssertEqual(records.first?.planName, "Name not recorded")
    }

    // MARK: - 感受 CRUD

    func testFeelingSaveOverwritesSameDay() async throws {
        let store = try makeStore()
        let day = "2026-12-07"
        try await store.save(DailyFeeling(dayKey: day, planID: "p1", moodValue: 0.2, text: "first"))
        try await store.save(DailyFeeling(dayKey: day, planID: "p1", moodValue: 0.8, text: "second"))

        let feeling = try await store.feeling(on: day, planID: "p1")
        XCTAssertNotNil(feeling)
        XCTAssertEqual(feeling?.moodValue, 0.8)
        XCTAssertEqual(feeling?.text, "second")
    }

    func testFeelingTextTruncatesToMaxLength() {
        let longText = String(repeating: "字", count: DailyFeeling.maxTextLength + 5)
        let feeling = DailyFeeling(dayKey: "2026-12-09", moodValue: 0.5, text: longText)

        XCTAssertEqual(feeling.text.count, DailyFeeling.maxTextLength)
        XCTAssertEqual(feeling.text, String(longText.prefix(DailyFeeling.maxTextLength)))
    }

    func testFeelingPreservesMultilineText() async throws {
        let store = try makeStore()
        let day = "2026-12-08"
        let text = "第一行\n第二行\n\n第四行"
        try await store.save(DailyFeeling(dayKey: day, planID: "p1", moodValue: 0.6, text: text))

        let feeling = try await store.feeling(on: day, planID: "p1")
        XCTAssertEqual(feeling?.text, text, "多行文本与换行符应原样保留")
    }

    func testFeelingDeleteRemovesWholeRow() async throws {
        let store = try makeStore()
        let day = "2026-12-07"
        try await store.save(DailyFeeling(dayKey: day, planID: "p1", moodValue: 0.5, text: "note"))
        try await store.delete(dayKey: day, planID: "p1")

        XCTAssertNil(try await store.feeling(on: day, planID: "p1"))
    }

    func testCalendarDotPrefersFootprintCompletionOverFeeling() {
        let plan = makePlan()
        let checkIn = plan.actions[0]
        let feeling = DailyFeeling(dayKey: "2026-12-07", moodValue: 0.9)

        // 有打卡记录：无论感受如何，状态点只按完成度，绝不用感受色（不出现双点）。
        var fullRecords: [ExecutionRecord] = []
        for i in 1...3 {
            fullRecords.append(record(plan: plan, action: checkIn, at: 9 + i, sequence: i))
        }
        XCTAssertEqual(
            CalendarView.dotState(records: fullRecords, feeling: feeling, isToday: false),
            .full
        )
        let partialRecords = [record(plan: plan, action: checkIn, at: 9, sequence: 1)]
        XCTAssertEqual(
            CalendarView.dotState(records: partialRecords, feeling: feeling, isToday: false),
            .partial
        )

        // 无打卡记录、只有感受：才用感受色点。
        XCTAssertEqual(
            CalendarView.dotState(records: [], feeling: feeling, isToday: false),
            .feeling(hex: MoodPalette.interpolatedHex(at: 0.9))
        )

        // 今天：打卡完成度不画点（状态看计划页）；但感受是独立事实，有感受就显示感受色点。
        XCTAssertEqual(
            CalendarView.dotState(records: [], feeling: feeling, isToday: true),
            .feeling(hex: MoodPalette.interpolatedHex(at: 0.9))
        )
        XCTAssertEqual(
            CalendarView.dotState(records: partialRecords, feeling: feeling, isToday: true),
            .feeling(hex: MoodPalette.interpolatedHex(at: 0.9))
        )
        // 今天无感受则无点。
        XCTAssertEqual(
            CalendarView.dotState(records: partialRecords, feeling: nil, isToday: true),
            .none
        )
    }

    func testAllFeelingsReturnsEveryDayForCalendarDots() async throws {
        let store = try makeStore()
        try await store.save(DailyFeeling(dayKey: "2026-12-05", planID: "p1", moodValue: 0.2))
        try await store.save(DailyFeeling(dayKey: "2026-12-09", planID: "p1", moodValue: 0.9))
        // 同一天同计划覆盖：批量读取也应只剩一条
        try await store.save(DailyFeeling(dayKey: "2026-12-09", planID: "p1", moodValue: 0.4))

        let all = try await store.allFeelings()
        XCTAssertEqual(all.count, 2)
        let byKey = Dictionary(uniqueKeysWithValues: all.map { ($0.dayKey, $0) })
        XCTAssertEqual(byKey["2026-12-05"]?.moodValue, 0.2)
        XCTAssertEqual(byKey["2026-12-09"]?.moodValue, 0.4, "编辑后的感受色应更新，日历点取最新 moodValue")
        // 色点颜色由 moodValue 插值得到，不同心情得不同色
        XCTAssertNotEqual(
            MoodPalette.interpolatedHex(at: 0.2),
            MoodPalette.interpolatedHex(at: 0.4)
        )
    }

    /// 当日感受按计划隔离：同一天不同计划各存一份，互不覆盖；删除也互不影响。
    func testFeelingIsScopedByPlan() async throws {
        let store = try makeStore()
        let day = "2026-12-07"
        try await store.save(DailyFeeling(
            dayKey: day, planID: "p1", planName: "Plan A", moodValue: 0.2, text: "A"
        ))
        try await store.save(DailyFeeling(
            dayKey: day, planID: "p2", planName: "Plan B", moodValue: 0.9, text: "B"
        ))

        let a = try await store.feeling(on: day, planID: "p1")
        let b = try await store.feeling(on: day, planID: "p2")
        XCTAssertEqual(a?.moodValue, 0.2)
        XCTAssertEqual(a?.planName, "Plan A")
        XCTAssertEqual(b?.moodValue, 0.9)
        XCTAssertEqual(b?.planName, "Plan B")
        XCTAssertEqual(try await store.allFeelings().count, 2)

        try await store.delete(dayKey: day, planID: "p1")
        XCTAssertNil(try await store.feeling(on: day, planID: "p1"))
        XCTAssertNotNil(try await store.feeling(on: day, planID: "p2"), "删一个计划的感受不应影响其他计划")
    }

    /// 保留首次创建时间：编辑同一条时 updatedAt 刷新、createdAt 可用外部传入保留。
    func testFeelingPreservesCreatedAt() async throws {
        let store = try makeStore()
        let day = "2026-12-07"
        let created = date(8)
        let updated = date(10)
        try await store.save(DailyFeeling(
            dayKey: day, planID: "p1", planName: "P", moodValue: 0.4,
            createdAt: created, updatedAt: updated
        ))
        let loaded = try await store.feeling(on: day, planID: "p1")
        XCTAssertEqual(loaded?.createdAt, created)
        XCTAssertEqual(loaded?.updatedAt, updated)
    }

    // MARK: - 派生规则

    func testMoodBandBoundaries() {
        XCTAssertEqual(MoodBand(moodValue: 0.19), .verySad)
        XCTAssertEqual(MoodBand(moodValue: 0.2), .sad)
        XCTAssertEqual(MoodBand(moodValue: 0.39), .sad)
        XCTAssertEqual(MoodBand(moodValue: 0.4), .neutral)
        XCTAssertEqual(MoodBand(moodValue: 0.59), .neutral)
        XCTAssertEqual(MoodBand(moodValue: 0.6), .happy)
        XCTAssertEqual(MoodBand(moodValue: 0.79), .happy)
        XCTAssertEqual(MoodBand(moodValue: 0.8), .veryHappy)
        XCTAssertEqual(MoodBand(moodValue: 1.0), .veryHappy)
    }

    func testMoodColorInterpolation() {
        // 0.125 落在 0.00(A08AA8) 与 0.25(8FA6C4) 锚点之间，各分量应在两端之间。
        let mid = MoodPalette.rgb(MoodPalette.interpolatedHex(at: 0.125))
        let low = MoodPalette.rgb("A08AA8")
        let high = MoodPalette.rgb("8FA6C4")
        XCTAssertTrue(mid.0 >= min(low.0, high.0) && mid.0 <= max(low.0, high.0))
        XCTAssertTrue(mid.1 >= min(low.1, high.1) && mid.1 <= max(low.1, high.1))
        XCTAssertTrue(mid.2 >= min(low.2, high.2) && mid.2 <= max(low.2, high.2))
        // 端点与裁剪。
        XCTAssertEqual(MoodPalette.interpolatedHex(at: 0), "A08AA8")
        XCTAssertEqual(MoodPalette.interpolatedHex(at: 1), "E8A47C")
        XCTAssertEqual(MoodPalette.interpolatedHex(at: -1), "A08AA8")
        XCTAssertEqual(MoodPalette.interpolatedHex(at: 2), "E8A47C")
    }

    // MARK: - 删除边界（事实层）

    func testClearRecordsKeepsFeeling() async throws {
        let store = try makeStore()
        let day = "2026-12-07"
        let record = ExecutionRecord(
            planID: "p", planName: "P", actionID: "a", actionName: "A",
            kind: .checkIn, timestamp: date(9), dayKey: day,
            delta: nil, sequence: 1
        )
        try await store.append([record])
        try await store.save(DailyFeeling(dayKey: day, planID: "p", moodValue: 0.6))

        try await store.clear(dayKey: day)
        XCTAssertTrue((try await store.records(on: day)).isEmpty)
        XCTAssertNotNil(try await store.feeling(on: day, planID: "p"))
    }

    func testDeletePlanKeepsFeeling() async throws {
        // 计划存在 UserDefaults，感受存在 GRDB；删计划不应触及感受。
        let planStore = UserDefaultsPlanRepository(defaults: defaults)
        let plan = Plan(name: "P", actions: [])
        try await planStore.upsert(plan)

        let store = try makeStore()
        try await store.save(DailyFeeling(dayKey: "2026-12-07", planID: plan.id, moodValue: 0.4))

        try await planStore.delete(id: plan.id)
        XCTAssertNotNil(try await store.feeling(on: "2026-12-07", planID: plan.id))
    }

    // MARK: - 通知链

    func testGRDBRepositoryPostsChange() async throws {
        let store = try makeStore()
        let expectation = XCTestExpectation(description: "planDidChange posted")
        let observer = NotificationCenter.default.addObserver(
            forName: .planDidChange, object: nil, queue: .main
        ) { _ in expectation.fulfill() }
        defer { NotificationCenter.default.removeObserver(observer) }

        let feeling = DailyFeeling(dayKey: "2026-12-07", moodValue: 0.5)
        try await store.save(feeling)
        await fulfillment(of: [expectation], timeout: 2)
    }

    // MARK: - 打卡快照与完成度

    private func makePlan() -> Plan {
        let checkIn = ActionInstance(
            name: "打卡", config: ActionConfig.checkIn(targetRounds: 3, window: nil, weekdays: [])
        )
        let counter = ActionInstance(
            name: "计数", config: ActionConfig.counter(step: 1, targetValue: 2, window: nil, weekdays: [])
        )
        return Plan(name: "P", actions: [checkIn, counter])
    }

    private func record(
        plan: Plan, action: ActionInstance, day: String = "2026-12-07", at hour: Int = 9,
        delta: Int? = nil, sequence: Int? = 1
    ) -> ExecutionRecord {
        ExecutionRecord(
            planID: plan.id, planName: plan.name,
            actionID: action.id, actionName: action.name,
            kind: action.config.kind, timestamp: date(hour), dayKey: day,
            delta: delta, sequence: sequence,
            planSnapshot: PlanSnapshot(plan: plan, at: date(hour))
        )
    }

    func testSnapshotCapturesTargetsAtCheckIn() {
        let plan = makePlan()
        let snapshot = PlanSnapshot(plan: plan, at: date(9))
        XCTAssertEqual(snapshot.actions.count, 2)
        XCTAssertEqual(snapshot.finiteActions.count, 2)
        XCTAssertTrue(snapshot.finiteActions.allSatisfy { $0.displayTotal != nil })
    }

    func testCompletionUsesSnapshotNotCurrentPlan() {
        let plan = makePlan()
        let checkIn = plan.actions[0]
        let counter = plan.actions[1]
        // 当天：打卡动作做满 3 次、计数做满 2 次 → full
        var records: [ExecutionRecord] = []
        for i in 1...3 {
            records.append(record(plan: plan, action: checkIn, at: 9 + i, sequence: i))
        }
        for _ in 1...2 {
            records.append(record(plan: plan, action: counter, at: 12, delta: 1, sequence: nil))
        }
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: records), .full)

        // 编辑计划（改目标、禁用计数动作）不影响历史记录里的快照，判定仍是 full。
        let edited = Plan(name: "P2", actions: [
            ActionInstance(id: checkIn.id, name: "打卡改名", config: .checkIn(targetRounds: 99, window: nil, weekdays: [])),
            ActionInstance(id: counter.id, name: "计数", config: .counter(step: 1, targetValue: 99, window: nil, weekdays: []), isEnabled: false),
        ])
        XCTAssertNotEqual(edited.name, plan.name)
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: records), .full,
                       "历史完成态只按记录快照判定，不随计划编辑变化")
    }

    func testPartialCompletion() {
        let plan = makePlan()
        let checkIn = plan.actions[0]
        // 只做满打卡、计数没做 → partial
        let records = (1...3).map { record(plan: plan, action: checkIn, at: 9 + $0, sequence: $0) }
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: records), .partial)
    }

    func testUnlimitedPlanCompletesAfterOneCheckIn() {
        // 纯无限方案：打一次即 full（日历绿点），不打卡无记录 → none。
        let action = ActionInstance(
            name: "随手记", config: .checkIn(targetRounds: nil, window: nil, weekdays: [])
        )
        let plan = Plan(name: "无限", actions: [action])
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: []), .none)
        let one = [record(plan: plan, action: action, sequence: 1)]
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: one), .full,
                       "无限动作打一次即完成，日历应显示绿点")
        let many = (1...5).map { record(plan: plan, action: action, sequence: $0) }
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: many), .full)
    }

    func testMixedPlanNeedsFiniteAndUnlimitedOnce() {
        // 混合方案：有上限动作需达上限，无限动作需至少一次，两者都满足才 full。
        let finite = ActionInstance(name: "打卡", config: .checkIn(targetRounds: 2, window: nil, weekdays: []))
        let unlimited = ActionInstance(name: "随手记", config: .checkIn(targetRounds: nil, window: nil, weekdays: []))
        let plan = Plan(name: "混合", actions: [finite, unlimited])
        // 只打满有限、无限没打 → partial
        let onlyFinite = (1...2).map { record(plan: plan, action: finite, sequence: $0) }
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: onlyFinite), .partial)
        // 各打一次（有限未达上限）→ partial
        let eachOnce = [record(plan: plan, action: finite, sequence: 1),
                        record(plan: plan, action: unlimited, sequence: 1)]
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: eachOnce), .partial)
        // 有限打满 2 次 + 无限打 1 次 → full
        let done = (1...2).map { record(plan: plan, action: finite, sequence: $0) }
            + [record(plan: plan, action: unlimited, sequence: 1)]
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: done), .full)
    }

    func testSnapshotSurvivesDatabaseRoundTrip() async throws {
        let store = try makeStore()
        let plan = makePlan()
        let rec = record(plan: plan, action: plan.actions[0])
        try await store.append([rec])

        let loaded = try await store.records(on: rec.dayKey)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.planSnapshot?.planName, "P")
        XCTAssertEqual(loaded.first?.planSnapshot?.actions.count, 2)
        XCTAssertEqual(ExecutionRecord.dayCompletion(from: loaded), .partial)
    }

    func testClearAllRecordsAndFeelings() async throws {
        let store = try makeStore()
        let plan = makePlan()
        let day1 = record(plan: plan, action: plan.actions[0], day: "2026-12-06")
        let day2 = record(plan: plan, action: plan.actions[0], day: "2026-12-07")
        try await store.append([day1, day2])
        try await store.save(DailyFeeling(dayKey: "2026-12-06", planID: "p", moodValue: 0.5))
        try await store.save(DailyFeeling(dayKey: "2026-12-07", planID: "p", moodValue: 0.7))

        try await store.clearAllRecords()
        try await store.clearAllFeelings()

        XCTAssertTrue((try await store.allRecords()).isEmpty)
        XCTAssertNil(try await store.feeling(on: "2026-12-06", planID: "p"))
        XCTAssertNil(try await store.feeling(on: "2026-12-07", planID: "p"))
    }

    // MARK: - 照片附件

    func testFeelingRoundTripWithPhotos() async throws {
        let store = try makeStore()
        let photos = [
            FeelingPhoto(id: "photo-1", createdAt: date(9)),
            FeelingPhoto(id: "photo-2", createdAt: date(10)),
        ]
        try await store.save(DailyFeeling(
            dayKey: "2026-12-07", planID: "p1", planName: "P1",
            moodValue: 0.6, text: "note", photos: photos
        ))
        let daily = try await store.feeling(on: "2026-12-07", planID: "p1")
        XCTAssertEqual(daily?.photos.map(\.id), ["photo-1", "photo-2"])
        XCTAssertEqual(
            daily?.photos.first?.createdAt.timeIntervalSince1970 ?? 0,
            date(9).timeIntervalSince1970,
            accuracy: 0.001
        )

        try await store.saveActionFeeling(ActionFeeling(
            dayKey: "2026-12-07", planID: "p1", actionID: "a1",
            planName: "P1", actionName: "A1",
            moodValue: 0.4, text: "", photos: [photos[1]]
        ))
        let action = try await store.actionFeeling(dayKey: "2026-12-07", planID: "p1", actionID: "a1")
        XCTAssertEqual(action?.photos.map(\.id), ["photo-2"])
    }

    func testFeelingWithoutPhotosLoadsEmptyArray() async throws {
        let store = try makeStore()
        try await store.save(DailyFeeling(dayKey: "2026-12-07", planID: "p1", moodValue: 0.5))
        let daily = try await store.feeling(on: "2026-12-07", planID: "p1")
        XCTAssertEqual(daily?.photos, [])
    }

    func testPhotoStoreResizesAndDeletesFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("idid-photo-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FeelingPhotoStore(directory: directory)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let source = UIGraphicsImageRenderer(
            size: CGSize(width: 2400, height: 1200),
            format: format
        ).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
        }
        let jpeg = try XCTUnwrap(source.jpegData(compressionQuality: 0.9))

        let photo = try store.save(imageData: jpeg, createdAt: date(9))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.originalURL(for: photo).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.thumbnailURL(for: photo).path))

        let original = try XCTUnwrap(UIImage(contentsOfFile: store.originalURL(for: photo).path))
        XCTAssertEqual(max(original.size.width, original.size.height), FeelingPhotoStore.maxPixelDimension, accuracy: 1)
        let thumb = try XCTUnwrap(UIImage(contentsOfFile: store.thumbnailURL(for: photo).path))
        XCTAssertEqual(max(thumb.size.width, thumb.size.height), FeelingPhotoStore.thumbnailPixelDimension, accuracy: 1)

        store.delete(photo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.originalURL(for: photo).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.thumbnailURL(for: photo).path))
    }

    func testPhotoStoreRejectsInvalidData() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("idid-photo-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FeelingPhotoStore(directory: directory)
        XCTAssertThrowsError(try store.save(imageData: Data([0x00, 0x01, 0x02])))
    }
}

