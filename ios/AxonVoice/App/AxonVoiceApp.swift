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

/// Launch requests from Siri, Shortcuts, the Action Button and the widget. The App Intent
/// runs in the app process, so a shared counter is enough.
@MainActor
@Observable
final class LaunchRouter {
    static let shared = LaunchRouter()
    private(set) var listenRequests = 0
    @ObservationIgnored private var handled = 0

    func requestListen() { listenRequests += 1 }

    /// True once per pending request.
    func consume() -> Bool {
        guard handled < listenRequests else { return false }
        handled = listenRequests
        return true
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
        let github = GitHubProvider(session: session, tokenSource: { secrets.read(.githubToken) })
        return AppModel(
            settings: settings,
            listener: SystemSpeechListener(),
            speaker: SystemSpeechSpeaker(),
            client: MeshClient(session: session),
            context: ContextGatherer(settings: settings, eventKit: eventKit, github: github),
            actions: ActionPerformer(eventKit: eventKit))
    }
}
