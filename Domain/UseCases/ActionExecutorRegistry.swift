import Foundation

/// 类型 → 触发类执行器的映射。用例只按注册表查执行器，没有任何类型 switch。
public struct ActionExecutorRegistry: Sendable {
    private let executors: [ActionKind: any TriggerActionExecutor]

    public init(_ executors: [any TriggerActionExecutor]) {
        self.executors = Dictionary(uniqueKeysWithValues: executors.map { ($0.kind, $0) })
    }

    public func executor(for kind: ActionKind) -> (any TriggerActionExecutor)? {
        executors[kind]
    }
}
