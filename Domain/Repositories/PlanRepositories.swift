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
    /// 只清某动作某一天的执行记录（长按已完成动作确认后调用），不影响同天其他动作。
    func clear(dayKey: String, actionID: String) async throws
    /// 清空全部执行记录（「清空足印」，开发阶段测试用）。
    func clearAllRecords() async throws
}

/// 当日感受的持久化抽象。dayKey + planID 联合唯一键，save 为 upsert（同联合键覆盖）。
public protocol FeelingRepository: Sendable {
    /// 取指定计划某一天的当日感受；nil = 该计划这天还没记过。
    func feeling(on dayKey: String, planID: String) async throws -> DailyFeeling?
    /// 全部当日感受（按计划分属，供日历渲染状态点）。
    func allFeelings() async throws -> [DailyFeeling]
    func save(_ feeling: DailyFeeling) async throws
    /// 删除指定计划某一天的当日感受。
    func delete(dayKey: String, planID: String) async throws
    /// 清空全部当日感受（「清空足印」，开发阶段测试用）。
    func clearAllFeelings() async throws

    // MARK: - 动作感受（dayKey + planID + actionID 联合唯一键，每个动作每天一份）

    /// 取指定动作某一天的当下感受；nil = 还没记过。
    func actionFeeling(dayKey: String, planID: String, actionID: String) async throws -> ActionFeeling?
    /// 某一天所有已记过感受的动作键（"planID|actionID"），供列表一次性判断空心/实心图标。
    func actionFeelingKeys(on dayKey: String) async throws -> Set<String>
    /// 保存（同联合键覆盖，createdAt 保留首次、updatedAt 刷新）。
    func saveActionFeeling(_ feeling: ActionFeeling) async throws
    /// 删除指定动作某一天的感受。
    func deleteActionFeeling(dayKey: String, planID: String, actionID: String) async throws
    /// 清空全部动作感受（「清空足印」，开发阶段测试用）。
    func clearAllActionFeelings() async throws
}
