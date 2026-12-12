import Foundation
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
        try await store.save(DailyFeeling(dayKey: day, moodValue: 0.2, text: "first"))
        try await store.save(DailyFeeling(dayKey: day, moodValue: 0.8, text: "second"))

        let feeling = try await store.feeling(on: day)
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
        try await store.save(DailyFeeling(dayKey: day, moodValue: 0.6, text: text))

        let feeling = try await store.feeling(on: day)
        XCTAssertEqual(feeling?.text, text, "多行文本与换行符应原样保留")
    }

    func testFeelingDeleteRemovesWholeRow() async throws {
        let store = try makeStore()
        let day = "2026-12-07"
        try await store.save(DailyFeeling(dayKey: day, moodValue: 0.5, text: "note"))
        try await store.delete(dayKey: day)

        XCTAssertNil(try await store.feeling(on: day))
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
        try await store.save(DailyFeeling(dayKey: day, moodValue: 0.6))

        try await store.clear(dayKey: day)
        XCTAssertTrue((try await store.records(on: day)).isEmpty)
        XCTAssertNotNil(try await store.feeling(on: day))
    }

    func testDeletePlanKeepsFeeling() async throws {
        // 计划存在 UserDefaults，感受存在 GRDB；删计划不应触及感受。
        let planStore = UserDefaultsPlanRepository(defaults: defaults)
        let plan = Plan(name: "P", actions: [])
        try await planStore.upsert(plan)

        let store = try makeStore()
        try await store.save(DailyFeeling(dayKey: "2026-12-07", moodValue: 0.4))

        try await planStore.delete(id: plan.id)
        XCTAssertNotNil(try await store.feeling(on: "2026-12-07"))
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
}
