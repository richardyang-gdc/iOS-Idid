import AppIntents

struct IDidShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DoneIntent(),
            phrases: [
                "Mark done in \(.applicationName)",
                "Log one in \(.applicationName)"
            ],
            shortTitle: "Done",
            systemImageName: "checkmark.circle.fill"
        )
    }
}
