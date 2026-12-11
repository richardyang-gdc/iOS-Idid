import AppIntents
import Foundation

/// 静默清空当前场景的运行记录，方便从头测试。
struct ClearScenarioIntent: AppIntent {
    static let title: LocalizedStringResource = "Clear Current Records"
    static let description = IntentDescription("Silently clear the round records of the current scenario in IDid.")

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await AppContainer.shared.clearRecords.execute()
        return .result(value: String(localized: "Today's records cleared."))
    }
}
