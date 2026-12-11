import Foundation

/// 方案编辑草稿：一次编辑会话内的可变副本。
///
/// 设计意图（草稿化）：编辑页所有改动——改名、提醒文本、动作增删改排序——
/// 只作用于这份值副本；只有点「保存」时才通过 `commit()` 产出 `Plan` 交给
/// `ManagePlanUseCase.save` 一次性落盘并刷新提醒排程。点「取消」直接丢弃草稿，
/// 存储层从未被触碰，因此「取消什么都不改」是结构性保证，而非靠调用方自觉。
///
/// 值类型 + 纯方法：排序/级联删除等规则集中在一处，可单测，UI 层不重复实现。
public struct PlanDraft: Sendable {
    public let id: String
    public var name: String
    public var reminderText: String?
    public var actions: [ActionInstance]

    public init(plan: Plan) {
        self.id = plan.id
        self.name = plan.name
        self.reminderText = plan.reminderText
        self.actions = plan.actions
    }

    /// 触发类动作（提醒作为内嵌配置，不在草稿列表里单独展示/排序）。
    public var triggerActions: [ActionInstance] {
        actions.filter { $0.config.channel == .trigger }
    }

    /// 某触发动作是否挂了至少一个提醒。
    public func hasReminder(for actionID: String) -> Bool {
        actions.contains { other in
            guard case .reminder(let target, _, _) = other.config else { return false }
            return target == actionID
        }
    }

    /// 更新方案名与默认提醒文本。空名/空文本由提交侧归一化，草稿保留原始输入。
    public mutating func setName(_ name: String, reminderText: String?) {
        self.name = name
        self.reminderText = reminderText
    }

    /// 重排触发动作；提醒动作固定排在触发之后，只对触发段做 move。
    public mutating func moveTrigger(from source: IndexSet, to destination: Int) {
        var triggers = triggerActions
        triggers.move(fromOffsets: source, toOffset: destination)
        let schedules = actions.filter { $0.config.channel != .trigger }
        actions = triggers + schedules
    }

    /// 删除触发动作，并级联删除引用它的提醒动作（悬空 ID 清除）。
    public mutating func removeTrigger(id actionID: String) {
        actions.removeAll { $0.id == actionID }
        removeReminders(targeting: actionID)
    }

    /// 用一个编辑后的动作及其提醒替换草稿中的旧版本：
    /// 删除同 ID 的旧触发动作 + 挂它的旧提醒，再写入新动作与新提醒。
    /// 新建（草稿中无同 ID）与编辑走同一条路径。
    public mutating func apply(action: ActionInstance, reminders: [ActionInstance]) {
        actions.removeAll { $0.id == action.id }
        removeReminders(targeting: action.id)
        actions.append(action)
        actions.append(contentsOf: reminders)
    }

    /// 产出最终方案；空名回退到原名，空提醒文本归一化为 nil。
    public func commit(fallbackName: String) -> Plan {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReminder = reminderText?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Plan(
            id: id,
            name: trimmedName.isEmpty ? fallbackName : trimmedName,
            reminderText: trimmedReminder?.isEmpty == true ? nil : trimmedReminder,
            actions: actions
        )
    }

    private mutating func removeReminders(targeting actionID: String) {
        actions.removeAll { other in
            guard case .reminder(let target, _, _) = other.config else { return false }
            return target == actionID
        }
    }
}
