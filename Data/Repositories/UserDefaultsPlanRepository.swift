import Foundation

/// 方案 + 启用态 + 运行态 + 执行记录 的 UserDefaults 实现。
/// 一个 actor 承载四个角色，串行访问并共享编解码器。模板由独立仓储负责。
/// 开发阶段直接替换旧 key，不写迁移/兼容层。
public actor UserDefaultsPlanRepository:
    PlanRepository, ActivePlanStore, ActionRuntimeRepository, ExecutionRecordRepository
{
    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private let plansKey = "idid.plans.v2"
    private let activeKey = "idid.plans.active.v2"
    private let runtimeKeyPrefix = "idid.plans.runtime.v2."
    private let recordsKey = "idid.records.v2"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - PlanRepository

    public func loadAll() async throws -> [Plan] {
        // 空态即纯空态：不再自动播种示例，靠界面上的「新建方案」显式创建。
        guard let data = defaults.data(forKey: plansKey) else { return [] }
        return (try? decoder.decode([Plan].self, from: data)) ?? []
    }

    public func upsert(_ plan: Plan) async throws {
        var list = try await loadAll()
        if let index = list.firstIndex(where: { $0.id == plan.id }) {
            list[index] = plan
        } else {
            list.append(plan)
        }
        persist(list)
    }

    public func delete(id: String) async throws {
        var list = try await loadAll()
        list.removeAll { $0.id == id }
        persist(list)
        if (try await loadID()) == id {
            try await saveID(list.first?.id ?? "")
        }
    }

    // MARK: - ActivePlanStore

    public func loadID() async throws -> String? {
        defaults.string(forKey: activeKey)
    }

    public func saveID(_ id: String) async throws {
        defaults.set(id, forKey: activeKey)
        postChange()
    }

    // MARK: - ActionRuntimeRepository

    public func load(actionID: String) async throws -> ActionRuntime {
        guard let data = defaults.data(forKey: runtimeKey(for: actionID)) else {
            return ActionRuntime(actionID: actionID, dayKey: "", counter: 0)
        }
        return try decoder.decode(ActionRuntime.self, from: data)
    }

    public func save(_ runtime: ActionRuntime) async throws {
        let data = try encoder.encode(runtime)
        defaults.set(data, forKey: runtimeKey(for: runtime.actionID))
        postChange()
    }

    public func clear(actionID: String) async throws {
        defaults.removeObject(forKey: runtimeKey(for: actionID))
        postChange()
    }

    // MARK: - ExecutionRecordRepository

    public func records(on dayKey: String) async throws -> [ExecutionRecord] {
        let all = try await allRecords()
        return all.filter { $0.dayKey == dayKey }
            .sorted { $0.timestamp < $1.timestamp }
    }

    public func append(_ newRecords: [ExecutionRecord]) async throws {
        guard !newRecords.isEmpty else { return }
        var all = try await allRecords()
        all.append(contentsOf: newRecords)
        guard let data = try? encoder.encode(all) else { return }
        defaults.set(data, forKey: recordsKey)
        postChange()
    }

    public func allRecords() async throws -> [ExecutionRecord] {
        guard let data = defaults.data(forKey: recordsKey) else { return [] }
        return (try? decoder.decode([ExecutionRecord].self, from: data)) ?? []
    }

    public func clear(dayKey: String) async throws {
        let remaining = (try? await allRecords())?.filter { $0.dayKey != dayKey } ?? []
        guard let data = try? encoder.encode(remaining) else { return }
        defaults.set(data, forKey: recordsKey)
        postChange()
    }

    public func clear(dayKey: String, actionID: String) async throws {
        let remaining = (try? await allRecords())?.filter {
            !($0.dayKey == dayKey && $0.actionID == actionID)
        } ?? []
        guard let data = try? encoder.encode(remaining) else { return }
        defaults.set(data, forKey: recordsKey)
        postChange()
    }

    public func clearAllRecords() async throws {
        defaults.removeObject(forKey: recordsKey)
        postChange()
    }

    // MARK: - Private

    private func persist(_ list: [Plan]) {
        guard let data = try? encoder.encode(list) else { return }
        defaults.set(data, forKey: plansKey)
        postChange()
    }

    private func runtimeKey(for id: String) -> String { runtimeKeyPrefix + id }

    private func postChange() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .planDidChange, object: self)
        }
    }
}
