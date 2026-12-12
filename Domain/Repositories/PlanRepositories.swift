import Foundation

/// 方案配置的持久化抽象。
public protocol PlanRepository: Sendable {
    func loadAll() async throws -> [Plan]
    func upsert(_ plan: Plan) async throws
    func delete(id: String) async throws
}

/// 当前启用方案 ID 的持久化抽象。
public protocol ActivePlanStore: Sendable {
    func loadID() async throws -> String?
    func saveID(_ id: String) async throws
}

/// 每个动作实例当天运行态的持久化抽象。
public protocol ActionRuntimeRepository: Sendable {
    func load(actionID: String) async throws -> ActionRuntime
    func save(_ runtime: ActionRuntime) async throws
    func clear(actionID: String) async throws
}

/// 执行记录的持久化抽象。
public protocol ExecutionRecordRepository: Sendable {
    func records(on dayKey: String) async throws -> [ExecutionRecord]
    func append(_ records: [ExecutionRecord]) async throws
    /// 全量记录，供协调器统计「哪些动作哪天已完成」。
    func allRecords() async throws -> [ExecutionRecord]
    func clear(dayKey: String) async throws
    /// 清空全部执行记录（「清空足印」，开发阶段测试用）。
    func clearAllRecords() async throws
}

/// 当日感受的持久化抽象。一天最多一份，save 为 upsert（同 dayKey 覆盖）。
public protocol FeelingRepository: Sendable {
    func feeling(on dayKey: String) async throws -> DailyFeeling?
    /// 全部感受，供日历给「仅有感受」的日期上色。
    func allFeelings() async throws -> [DailyFeeling]
    func save(_ feeling: DailyFeeling) async throws
    func delete(dayKey: String) async throws
    /// 清空全部当日感受（「清空足印」，开发阶段测试用）。
    func clearAllFeelings() async throws
}
