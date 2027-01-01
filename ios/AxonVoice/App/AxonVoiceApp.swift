import SwiftUI

@main
struct AxonVoiceApp: App {
    @State private var model: AppModel
    private let router = LaunchRouter.shared

    init() {
        _model = State(initialValue: AppEnvironment.makeModel())
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(model)
                .environment(router)
        }
    }
}

/// Launch requests. The App Intent (Siri, Shortcuts, the Action Button) runs in the app
/// process and asks to listen at once; a deep link or the widget only asks the screen to
/// invite a tap, since opening a URL is not consent to record.
@MainActor
@Observable
final class LaunchRouter {
    enum Request: Equatable { case listen, prompt }

    static let shared = LaunchRouter()
    private(set) var revision = 0
    @ObservationIgnored private var pending: Request?

    func requestListen() { pending = .listen; revision += 1 }
    func requestPrompt() {
        if pending != .listen { pending = .prompt }
        revision += 1
    }

    /// The pending request, once.
    func consume() -> Request? {
        defer { pending = nil }
        return pending
    }
}

@MainActor
enum AppEnvironment {
    static var isUITesting: Bool { ProcessInfo.processInfo.arguments.contains("-ui-testing") }

    static func makeModel() -> AppModel {
        #if DEBUG
        if isUITesting { return UITestSupport.makeModel() }
        #endif
        let settings = AppSettings(secrets: KeychainStore())
        let eventKit = EventKitProvider()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        let secrets = settings.secrets
        let audio = SystemAudioSession()
        let github = GitHubProvider(session: session, tokenSource: { secrets.read(.githubToken) })
        return AppModel(
            settings: settings,
            listener: SystemSpeechListener(),
            speaker: SystemSpeechSpeaker(),
            client: MeshClient(session: session),
            context: ContextGatherer(settings: settings, eventKit: eventKit, github: github),
            actions: ActionPerformer(eventKit: eventKit),
            audio: audio)
    }
}
