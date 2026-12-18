import Foundation
import GRDB

/// 执行记录与感受的 GRDB(SQLite) 实现：执行记录 + 当日感受 + 动作当下感受。
/// - 执行记录是不可变事实层；当日感受按 (day_key, plan_id) 一计划一天一份。
/// - 写入后继续发 `.planDidChange`，保持上层 ViewModel 零改动。
/// - schema 走 DatabaseMigrator；UserDefaults 旧数据用一次性 DTO 迁移，幂等。
public actor GRDBStore: ExecutionRecordRepository, FeelingRepository {
    private let dbQueue: DatabaseQueue
    private let defaults: UserDefaults

    private static let migratedKey = "idid.db.migrated.v1"
    private static let legacyRecordsKey = "idid.records.v2"
    /// 库内固定占位，不随系统语言变化；展示层再本地化。
    private static let legacyPlanName = "Name not recorded"

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    /// 计划快照与 JSON 文本互转；列可为 NULL（旧记录无快照，判定跳过）。
    private static let snapshotEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static let snapshotDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private static func encodeSnapshot(_ snapshot: PlanSnapshot?) -> String? {
        guard let snapshot, let data = try? snapshotEncoder.encode(snapshot) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    fileprivate static func decodeSnapshot(_ text: String?) -> PlanSnapshot? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? snapshotDecoder.decode(PlanSnapshot.self, from: data)
    }

    /// 感受照片引用数组与 JSON 文本互转；列缺字段/坏数据时安全回落为空数组。
    fileprivate static func encodePhotos(_ photos: [FeelingPhoto]) -> String {
        guard let data = try? JSONEncoder().encode(photos),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }
    fileprivate static func decodePhotos(_ text: String) -> [FeelingPhoto] {
        guard let data = text.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([FeelingPhoto].self, from: data)) ?? []
    }

    // MARK: - 初始化与迁移

    /// - Parameter dbURL: sqlite 文件完整路径（含文件名）。
    /// - Parameter defaults: 旧数据所在的 UserDefaults，测试可传独立 suite。
    public init(dbURL: URL, defaults: UserDefaults = .standard) throws {
        self.defaults = defaults
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: dbURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        self.dbQueue = try DatabaseQueue(path: dbURL.path)

        try Self.makeMigrator(defaults: defaults).migrate(dbQueue)

        // 只认 migratedKey 作为「迁移完成」的唯一真相源：
        // 迁移中途崩溃时标记未写，下次启动必须重试（INSERT OR REPLACE 幂等，不会重复）。
        // 不能用「数据库文件是否存在」判断——migrator 已先建表，文件必然存在，
        // 那样会把失败后的重试路径永久堵死，导致历史数据残留丢失。
        if !defaults.bool(forKey: Self.migratedKey) {
            try Self.migrateLegacyRecordsIfNeeded(dbQueue: dbQueue, defaults: defaults)
        }
    }

    private static let plansDefaultsKey = "idid.plans.v2"
    private static let activePlanDefaultsKey = "idid.plans.active.v2"

    private static func makeMigrator(defaults: UserDefaults) -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_createTables") { db in
            try db.create(table: "execution_records", ifNotExists: true) { table in
                table.column("id", .text).primaryKey()
                table.column("plan_id", .text).notNull()
                table.column("plan_name", .text).notNull()
                table.column("action_id", .text).notNull()
                table.column("action_name", .text).notNull()
                table.column("kind_raw", .text).notNull()
                table.column("timestamp", .text).notNull()
                table.column("day_key", .text).notNull()
                table.column("delta", .integer)
                table.column("sequence", .integer)
                table.column("note", .text).notNull().defaults(to: "")
            }
            try db.create(index: "idx_exec_records_day", on: "execution_records", columns: ["day_key"], ifNotExists: true)
            try db.create(index: "idx_exec_records_plan", on: "execution_records", columns: ["plan_id"], ifNotExists: true)

            try db.create(table: "daily_feelings", ifNotExists: true) { table in
                table.column("day_key", .text).primaryKey()
                table.column("mood_value", .double).notNull()
                table.column("text", .text).notNull().defaults(to: "")
                table.column("updated_at", .text).notNull()
            }

            try db.create(table: "tags", ifNotExists: true) { table in
                table.column("id", .text).primaryKey()
                table.column("name", .text).notNull()
                table.column("color", .text)
            }
            try db.create(table: "record_tags", ifNotExists: true) { table in
                table.column("record_id", .text).notNull()
                table.column("tag_id", .text).notNull()
                table.primaryKey(["record_id", "tag_id"])
            }
            try db.create(table: "feeling_tags", ifNotExists: true) { table in
                table.column("day_key", .text).notNull()
                table.column("tag_id", .text).notNull()
                table.primaryKey(["day_key", "tag_id"])
            }
        }
        // v2：执行记录携带打卡当时的完整计划配置快照，完成度判定不再依赖当前计划。
        migrator.registerMigration("v2_planSnapshot") { db in
            try db.alter(table: "execution_records") { table in
                table.add(column: "plan_snapshot", .text)
            }
        }
        // v3：动作级「当下感受」表。与 daily_feelings 平行、不改动旧表，零迁移风险。
        // 联合主键 = 某天 + 某计划 + 某动作，一天一动作一份；保留快照名与双时间戳供影片生成取数。
        migrator.registerMigration("v3_actionFeelings") { db in
            try db.create(table: "action_feelings", ifNotExists: true) { table in
                table.column("day_key", .text).notNull()
                table.column("plan_id", .text).notNull()
                table.column("action_id", .text).notNull()
                table.column("plan_name", .text).notNull().defaults(to: "")
                table.column("action_name", .text).notNull().defaults(to: "")
                table.column("mood_value", .double).notNull()
                table.column("text", .text).notNull().defaults(to: "")
                table.column("created_at", .text).notNull()
                table.column("updated_at", .text).notNull()
                table.primaryKey(["day_key", "plan_id", "action_id"])
            }
            // 影片生成按「计划+动作」跨天聚合情绪曲线，联合索引覆盖取数路径。
            try db.create(
                index: "idx_action_feelings_plan_action",
                on: "action_feelings",
                columns: ["plan_id", "action_id"],
                ifNotExists: true
            )
        }
        // v4：当日感受关联到具体计划，主键改为 (day_key, plan_id)，补 plan_name 快照与
        // created_at，供计划切换隔离与按计划生成影片。旧行按当天记录/当前启用计划回填。
        migrator.registerMigration("v4_planScopedDailyFeelings") { db in
            try Self.migrateDailyFeelingsToPlanScoped(db: db, defaults: defaults)
        }
        // v5：感受照片附件引用（JSON 数组）。两表各加一列，旧行默认空数组；
        // 图片文件由 FeelingPhotoStore 管理，数据库只存 id 与创建时间。
        migrator.registerMigration("v5_feelingPhotos") { db in
            try db.alter(table: "daily_feelings") { table in
                table.add(column: "photos", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "action_feelings") { table in
                table.add(column: "photos", .text).notNull().defaults(to: "[]")
            }
        }
        return migrator
    }

    /// v4 迁移：重建 daily_feelings 为计划级联合主键表并回填旧数据。
    /// 归属规则：当天 execution_records 只含一个 planID 时归该计划（取当时名称快照）；
    /// 跨多个计划或当天无记录时归迁移时的当前启用计划；都没有则留在空 planID 下。
    /// createdAt 用旧行的 updated_at 回填，保证旧数据首次记录时间不丢。
    private static func migrateDailyFeelingsToPlanScoped(db: Database, defaults: UserDefaults) throws {
        var planNameByID: [String: String] = [:]
        if let data = defaults.data(forKey: plansDefaultsKey),
           let plans = try? JSONDecoder().decode([Plan].self, from: data) {
            for plan in plans { planNameByID[plan.id] = plan.name }
        }
        let activeID = defaults.string(forKey: activePlanDefaultsKey) ?? ""

        let legacyRows = try Row.fetchAll(
            db,
            sql: "SELECT day_key, mood_value, text, updated_at FROM daily_feelings"
        )
        try db.create(table: "daily_feelings_v4") { table in
            table.column("day_key", .text).notNull()
            table.column("plan_id", .text).notNull()
            table.column("plan_name", .text).notNull().defaults(to: "")
            table.column("mood_value", .double).notNull()
            table.column("text", .text).notNull().defaults(to: "")
            table.column("created_at", .text).notNull()
            table.column("updated_at", .text).notNull()
            table.primaryKey(["day_key", "plan_id"])
        }
        for row in legacyRows {
            let dayKey: String = row["day_key"]
            let moodValue: Double = row["mood_value"]
            let text: String = row["text"]
            let updatedAt: String = row["updated_at"]

            let dayRecords = try Row.fetchAll(
                db,
                sql: """
                SELECT plan_id, plan_name FROM execution_records
                WHERE day_key = ? ORDER BY timestamp DESC
                """,
                arguments: [dayKey]
            )
            let distinctPlanIDs = Set(dayRecords.map { $0["plan_id"] as String })

            var planID = ""
            var planName = ""
            if distinctPlanIDs.count == 1, let onlyID = distinctPlanIDs.first {
                planID = onlyID
                let recordedName = dayRecords.compactMap { record -> String? in
                    let id: String = record["plan_id"]
                    let name: String = record["plan_name"]
                    return (id == onlyID && !name.isEmpty && name != legacyPlanName) ? name : nil
                }.first
                planName = recordedName ?? planNameByID[onlyID] ?? ""
            } else if !activeID.isEmpty {
                planID = activeID
                planName = planNameByID[activeID] ?? ""
            }
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO daily_feelings_v4
                    (day_key, plan_id, plan_name, mood_value, text, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [dayKey, planID, planName, moodValue, text, updatedAt, updatedAt]
            )
        }
        try db.execute(sql: "DROP TABLE daily_feelings")
        try db.execute(sql: "ALTER TABLE daily_feelings_v4 RENAME TO daily_feelings")
        // 影片生成按计划跨天聚合当日情绪曲线，索引覆盖该读取路径。
        try db.create(
            index: "idx_daily_feelings_plan_day",
            on: "daily_feelings",
            columns: ["plan_id", "day_key"],
            ifNotExists: true
        )
    }

    /// 旧 JSON 里没有 planName 字段，必须用专用 DTO 解码，否则整体解码失败、历史全丢。
    private struct LegacyExecutionRecord: Decodable {
        let id: String
        let planID: String
        let actionID: String
        let actionName: String
        let kindRaw: String
        let timestamp: Date
        let dayKey: String
        let delta: Int?
        let sequence: Int?
        let note: String
    }

    /// 静态方法：从 init（非隔离上下文）调用，所有状态显式传参，避免 actor 隔离错误。
    private static func migrateLegacyRecordsIfNeeded(dbQueue: DatabaseQueue, defaults: UserDefaults) throws {
        guard let data = defaults.data(forKey: legacyRecordsKey) else {
            // 没有旧数据也是一次成功迁移。
            defaults.set(true, forKey: migratedKey)
            return
        }
        let decoder = JSONDecoder()
        guard let legacy = try? decoder.decode([LegacyExecutionRecord].self, from: data) else {
            // 解码失败：不写完成标记，下次启动重试。
            return
        }
        try dbQueue.write { db in
            for item in legacy {
                let record = ExecutionRecord(
                    id: item.id,
                    planID: item.planID,
                    planName: Self.legacyPlanName,
                    actionID: item.actionID,
                    actionName: item.actionName,
                    kind: ActionKind(rawValue: item.kindRaw) ?? .checkIn,
                    timestamp: item.timestamp,
                    dayKey: item.dayKey,
                    delta: item.delta,
                    sequence: item.sequence,
                    note: item.note
                )
                try Self.insert(record, into: db)
            }
        }
        defaults.set(true, forKey: migratedKey)
    }

    // MARK: - ExecutionRecordRepository

    public func records(on dayKey: String) async throws -> [ExecutionRecord] {
        try await dbQueue.read { db in
            let rows = try DBExecutionRecord.fetchAll(
                db,
                sql: "SELECT * FROM execution_records WHERE day_key = ? ORDER BY timestamp ASC",
                arguments: [dayKey]
            )
            return rows.map { $0.toDomain() }
        }
    }

    public func append(_ newRecords: [ExecutionRecord]) async throws {
        guard !newRecords.isEmpty else { return }
        try await dbQueue.write { db in
            for record in newRecords {
                try Self.insert(record, into: db)
            }
        }
        postChange()
    }

    public func allRecords() async throws -> [ExecutionRecord] {
        try await dbQueue.read { db in
            let rows = try DBExecutionRecord.fetchAll(
                db,
                sql: "SELECT * FROM execution_records ORDER BY timestamp ASC"
            )
            return rows.map { $0.toDomain() }
        }
    }

    public func clear(dayKey: String) async throws {
        try await dbQueue.write { db in
            // 只删执行记录，不动当天感受（事实层边界）。
            try db.execute(sql: "DELETE FROM execution_records WHERE day_key = ?", arguments: [dayKey])
        }
        postChange()
    }

    public func clear(dayKey: String, actionID: String) async throws {
        try await dbQueue.write { db in
            // 只删该动作当天的执行记录，不动同天其他动作与感受。
            try db.execute(
                sql: "DELETE FROM execution_records WHERE day_key = ? AND action_id = ?",
                arguments: [dayKey, actionID]
            )
        }
        postChange()
    }

    public func clearAllRecords() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM execution_records")
        }
        postChange()
    }

    public func clearAllFeelings() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM daily_feelings")
        }
        postChange()
    }

    // MARK: - FeelingRepository

    public func feeling(on dayKey: String, planID: String) async throws -> DailyFeeling? {
        try await dbQueue.read { db in
            guard let row = try DBDailyFeeling.fetchOne(
                db,
                sql: "SELECT * FROM daily_feelings WHERE day_key = ? AND plan_id = ?",
                arguments: [dayKey, planID]
            ) else { return nil }
            return row.toDomain()
        }
    }

    public func allFeelings() async throws -> [DailyFeeling] {
        try await dbQueue.read { db in
            let rows = try DBDailyFeeling.fetchAll(db, sql: "SELECT * FROM daily_feelings")
            return rows.map { $0.toDomain() }
        }
    }

    public func save(_ feeling: DailyFeeling) async throws {
        // arguments 在闭包内构造：DailyFeeling 是 Sendable，避免非 Sendable 数组被 @Sendable 闭包捕获。
        try await dbQueue.write { db in
            let arguments: [DatabaseValueConvertible?] = [
                feeling.dayKey,
                feeling.planID,
                feeling.planName,
                feeling.moodValue,
                feeling.text,
                GRDBStore.encodePhotos(feeling.photos),
                GRDBStore.encodeDate(feeling.createdAt),
                GRDBStore.encodeDate(feeling.updatedAt),
            ]
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO daily_feelings
                    (day_key, plan_id, plan_name, mood_value, text, photos, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: StatementArguments(arguments)
            )
        }
        postChange()
    }

    public func delete(dayKey: String, planID: String) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM daily_feelings WHERE day_key = ? AND plan_id = ?",
                arguments: [dayKey, planID]
            )
        }
        postChange()
    }

    // MARK: - FeelingRepository：动作感受

    public func actionFeeling(dayKey: String, planID: String, actionID: String) async throws -> ActionFeeling? {
        try await dbQueue.read { db in
            guard let row = try DBActionFeeling.fetchOne(
                db,
                sql: """
                SELECT * FROM action_feelings
                WHERE day_key = ? AND plan_id = ? AND action_id = ?
                """,
                arguments: [dayKey, planID, actionID]
            ) else { return nil }
            return row.toDomain()
        }
    }

    public func actionFeelingKeys(on dayKey: String) async throws -> Set<String> {
        try await dbQueue.read { db in
            // 复用 DBActionFeeling 解码，避免 Row 下标类型转换的版本差异。
            let rows = try DBActionFeeling.fetchAll(
                db,
                sql: "SELECT * FROM action_feelings WHERE day_key = ?",
                arguments: [dayKey]
            )
            return Set(rows.map { "\($0.planID)|\($0.actionID)" })
        }
    }

    public func saveActionFeeling(_ feeling: ActionFeeling) async throws {
        // arguments 在闭包内构造：ActionFeeling 是 Sendable，避免非 Sendable 数组被 @Sendable 闭包捕获。
        try await dbQueue.write { db in
            let arguments: [DatabaseValueConvertible?] = [
                feeling.dayKey,
                feeling.planID,
                feeling.actionID,
                feeling.planName,
                feeling.actionName,
                feeling.moodValue,
                feeling.text,
                GRDBStore.encodePhotos(feeling.photos),
                GRDBStore.encodeDate(feeling.createdAt),
                GRDBStore.encodeDate(feeling.updatedAt),
            ]
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO action_feelings
                    (day_key, plan_id, action_id, plan_name, action_name,
                     mood_value, text, photos, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: StatementArguments(arguments)
            )
        }
        postChange()
    }

    public func deleteActionFeeling(dayKey: String, planID: String, actionID: String) async throws {
        try await dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM action_feelings WHERE day_key = ? AND plan_id = ? AND action_id = ?",
                arguments: [dayKey, planID, actionID]
            )
        }
        postChange()
    }

    public func clearAllActionFeelings() async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM action_feelings")
        }
        postChange()
    }

    // MARK: - 私有：写记录与编解码

    private static func insert(_ record: ExecutionRecord, into db: Database) throws {
        let arguments: [DatabaseValueConvertible?] = [
            record.id,
            record.planID,
            record.planName,
            record.actionID,
            record.actionName,
            record.kindRaw,
            encodeDate(record.timestamp),
            record.dayKey,
            optionalInt(record.delta),
            optionalInt(record.sequence),
            record.note,
            Self.encodeSnapshot(record.planSnapshot),
        ]
        try db.execute(
            sql: """
            INSERT OR REPLACE INTO execution_records
                (id, plan_id, plan_name, action_id, action_name, kind_raw,
                 timestamp, day_key, delta, sequence, note, plan_snapshot)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: StatementArguments(arguments)
        )
    }

    private static func optionalInt(_ value: Int?) -> DatabaseValueConvertible? {
        guard let value else { return nil }
        return value as DatabaseValueConvertible
    }

    private static func encodeDate(_ date: Date) -> String {
        isoFormatter.string(from: date)
    }

    fileprivate static func decodeDate(_ string: String) -> Date {
        isoFormatter.date(from: string) ?? Date(timeIntervalSince1970: 0)
    }

    private func postChange() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .planDidChange, object: self)
        }
    }
}

// MARK: - GRDB 记录类型（CodingKeys 显式映射 snake_case 列名）

private struct DBExecutionRecord: FetchableRecord, Decodable {
    let id: String
    let planID: String
    let planName: String
    let actionID: String
    let actionName: String
    let kindRaw: String
    let timestamp: String
    let dayKey: String
    let delta: Int?
    let sequence: Int?
    let note: String
    let planSnapshot: String?

    enum CodingKeys: String, CodingKey {
        case id
        case planID = "plan_id"
        case planName = "plan_name"
        case actionID = "action_id"
        case actionName = "action_name"
        case kindRaw = "kind_raw"
        case timestamp
        case dayKey = "day_key"
        case delta
        case sequence
        case note
        case planSnapshot = "plan_snapshot"
    }

    func toDomain() -> ExecutionRecord {
        ExecutionRecord(
            id: id,
            planID: planID,
            planName: planName,
            actionID: actionID,
            actionName: actionName,
            kind: ActionKind(rawValue: kindRaw) ?? .checkIn,
            timestamp: GRDBStore.decodeDate(timestamp),
            dayKey: dayKey,
            delta: delta,
            sequence: sequence,
            note: note,
            planSnapshot: GRDBStore.decodeSnapshot(planSnapshot)
        )
    }
}

private struct DBDailyFeeling: FetchableRecord, Decodable {
    let dayKey: String
    let planID: String
    let planName: String
    let moodValue: Double
    let text: String
    let photos: String
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case dayKey = "day_key"
        case planID = "plan_id"
        case planName = "plan_name"
        case moodValue = "mood_value"
        case text
        case photos
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    func toDomain() -> DailyFeeling {
        DailyFeeling(
            dayKey: dayKey,
            planID: planID,
            planName: planName,
            moodValue: moodValue,
            text: text,
            photos: GRDBStore.decodePhotos(photos),
            createdAt: GRDBStore.decodeDate(createdAt),
            updatedAt: GRDBStore.decodeDate(updatedAt)
        )
    }
}

private struct DBActionFeeling: FetchableRecord, Decodable {
    let dayKey: String
    let planID: String
    let actionID: String
    let planName: String
    let actionName: String
    let moodValue: Double
    let text: String
    let photos: String
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case dayKey = "day_key"
        case planID = "plan_id"
        case actionID = "action_id"
        case planName = "plan_name"
        case actionName = "action_name"
        case moodValue = "mood_value"
        case text
        case photos
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    func toDomain() -> ActionFeeling {
        ActionFeeling(
            dayKey: dayKey,
            planID: planID,
            actionID: actionID,
            planName: planName,
            actionName: actionName,
            moodValue: moodValue,
            text: text,
            photos: GRDBStore.decodePhotos(photos),
            createdAt: GRDBStore.decodeDate(createdAt),
            updatedAt: GRDBStore.decodeDate(updatedAt)
        )
    }
}
