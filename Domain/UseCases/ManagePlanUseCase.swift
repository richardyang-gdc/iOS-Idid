import Foundation

/// 方案编排。所有会改变 pending 的写操作都经统一入口按「当前启用方案」重排，
/// 不再接收被保存方案的 plan 作为排程真相源——保存非启用方案不会污染当前提醒。
public struct ManagePlanUseCase: Sendable {
    private let planRepo: any PlanRepository
    private let activeStore: any ActivePlanStore
    private let refreshReminders: RefreshRemindersUseCase

    public init(
        planRepo: any PlanRepository,
        activeStore: any ActivePlanStore,
        refreshReminders: RefreshRemindersUseCase
    ) {
        self.planRepo = planRepo
        self.activeStore = activeStore
        self.refreshReminders = refreshReminders
    }

    // MARK: - 方案

    /// 保存方案（新建或更新），随后按当前启用方案补齐提醒排程。
    public func save(_ plan: Plan) async throws {
        let cleaned = sanitize(plan)
        try await planRepo.upsert(cleaned)
        try await refreshReminders.execute()
    }

    /// 切换当前启用方案，补齐新方案排程。
    public func activate(id: String) async throws {
        try await activeStore.saveID(id)
        try await refreshReminders.execute()
    }

    /// 删除方案。删除被监视动作时，同步删除引用它的提醒动作，不留悬空 ID。
    public func deletePlan(id: String) async throws {
        let plans = try await planRepo.loadAll()
        try await planRepo.delete(id: id)
        if (try? await activeStore.loadID()) == id {
            if let first = plans.first(where: { $0.id != id }) {
                try await activeStore.saveID(first.id)
            } else {
                try await activeStore.saveID("")
            }
        }
        // 方案集合与 activeID 变更只重排一次，真相源统一取 activeStore。
        try await refreshReminders.execute()
    }

    /// 在当前方案里删除一个动作；引用它的提醒动作一并删除（级联，评审 A4）。
    public func deleteAction(actionID: String, in plan: Plan) async throws {
        var updated = plan
        updated.actions.removeAll { $0.id == actionID }
        // 悬空提醒清除：targetActionID 指向已删除动作的提醒一并移除。
        updated.actions.removeAll { action in
            guard case .reminder(let targetID, _, _) = action.config else { return false }
            return targetID == actionID
        }
        try await save(updated)
    }

    // MARK: - Private

    /// 清理悬空提醒：targetActionID 指向不存在动作、或自身被禁用的提醒移除。
    private func sanitize(_ plan: Plan) -> Plan {
        var result = plan
        let triggerIDs = Set(result.actions.filter { $0.config.channel == .trigger }.map(\.id))
        result.actions.removeAll { action in
            guard case .reminder(let targetID, _, _) = action.config else { return false }
            return !triggerIDs.contains(targetID)
        }
        return result
    }
}
