import AppIntents

/// "Ask Mesh": opens the app straight into listening. Works from Siri, Shortcuts, the
/// Action Button and Spotlight.
struct AskMeshIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Mesh"
    static let description = IntentDescription("Opens Mesh and starts listening.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        LaunchRouter.shared.requestListen()
        return .result()
    }
}

struct AxonVoiceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskMeshIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Talk to \(.applicationName)",
            ],
            shortTitle: "Ask Mesh",
            systemImageName: "mic.fill")
    }
}
