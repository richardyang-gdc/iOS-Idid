import Foundation

/// 触发类动作（打卡/计数）：参与按钮链路，由 registry 管理。
/// 加新触发动作 = 实现一个此协议的执行器，引擎与用例不改。
public protocol TriggerActionExecutor: Sendable {
    var kind: ActionKind { get }

    /// 类型自己的判定：星期 / 时段 / 上限。全局防误触由用例在进入遍历前判一次。
    func canExecute(
        _ config: ActionConfig,
        runtime: ActionRuntime,
        context: TriggerContext
    ) -> Bool

    /// 执行并更新运行态，返回结构化反馈（不含本地化文案）。
    func execute(
        _ config: ActionConfig,
        runtime: inout ActionRuntime,
        context: TriggerContext
    ) -> ActionFeedback
}
