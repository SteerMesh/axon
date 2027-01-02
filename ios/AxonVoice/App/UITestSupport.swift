#if DEBUG
import Foundation

/// Debug-only wiring for UI tests and screenshots (`-ui-testing` launch argument): a mock
/// `URLProtocol` stands in for the Mesh host, and speech in and out is simulated.
@MainActor
enum UITestSupport {
    static func makeModel() -> AppModel {
        let arguments = ProcessInfo.processInfo.arguments
        let defaults = UserDefaults(suiteName: "ui-testing")!
        defaults.removePersistentDomain(forName: "ui-testing")
        let settings = AppSettings(defaults: defaults, secrets: MemoryStore([.meshToken: "ui-test-token"]))
        settings.useCalendar = false
        settings.useReminders = false
        settings.useGitHub = false
        settings.baseURL = "https://mesh.example.test:8444"

        MockMeshProtocol.mode = arguments.contains("-mock-unreachable") ? .unreachable
            : arguments.contains("-mock-two-actions") ? .twoActions : .reply
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMeshProtocol.self]
        let session = URLSession(configuration: configuration)

        let model = AppModel(
            settings: settings,
            listener: ScriptedListener(transcript: "What's on my plate this afternoon?"),
            speaker: SilentSpeaker(),
            client: MeshClient(session: session),
            context: ContextGatherer(settings: settings, eventKit: nil, github: nil),
            actions: ActionPerformer(eventKit: nil),
            audio: SystemAudioSession())
        model.silenceTimeout = .seconds(120)
        return model
    }
}

/// Emits the transcript word by word, then waits to be stopped.
@MainActor
final class ScriptedListener: SpeechListening {
    let transcript: String
    private var task: Task<Void, Never>?
    init(transcript: String) { self.transcript = transcript }

    func start(locale: Locale, onPartial: @escaping @MainActor (String) -> Void) async throws(ListenError) {
        let words = transcript.split(separator: " ")
        task = Task {
            for count in 1...words.count {
                try? await Task.sleep(for: .milliseconds(120))
                if Task.isCancelled { return }
                onPartial(words.prefix(count).joined(separator: " "))
            }
        }
    }

    func stop() async -> String {
        task?.cancel()
        return transcript
    }

    func cancel() { task?.cancel() }
}

/// "Speaks" for a moment without audio.
@MainActor
final class SilentSpeaker: SpeechSpeaking {
    private var stopped = false
    func speak(_ text: String, preferredLanguage: String) async {
        stopped = false
        for _ in 0..<10 where !stopped { try? await Task.sleep(for: .milliseconds(100)) }
    }
    func stop() { stopped = true }
}

/// The mock Mesh host.
final class MockMeshProtocol: URLProtocol, @unchecked Sendable {
    enum Mode: Sendable { case reply, twoActions, unreachable }
    nonisolated(unsafe) static var mode: Mode = .reply

    static let replyBody = #"""
    ```pa-reply
    {"say": "You have the DRIFT review at three, and two pull requests are waiting on mesh.", "show": "15:00–16:00 DRIFT review (Zoom)\nmesh: #201 feat x, #202 fix y · CI green\nDue today 17:00: Send invoice to client", "actions": [{"id": "remind-invoice", "kind": "create_reminder", "label": "Remind me at 4:30", "params": {"title": "Send invoice to client", "due": "2027-01-01T16:30:00-05:00"}}, {"id": "open-201", "kind": "open_pr", "label": "Open PR #201", "params": {"repo": "SteerMesh/mesh", "number": 201}}, {"id": "draft-ana", "kind": "compose_message", "label": "Tell Ana I'm late", "params": {"to": "Ana", "body": "Running 10 minutes late to the DRIFT review."}}, {"id": "more", "kind": "reply", "label": "What about tomorrow?", "params": {"text": "What about tomorrow?"}}]}
    ```
    """#

    /// A reply with two actions, so one card sits alone in the grid's only row.
    static let twoActionsBody = #"""
    ```pa-reply
    {"say": "You're free after three.", "actions": [{"id": "remind-invoice", "kind": "create_reminder", "label": "Remind me at 4:30", "params": {"title": "Send invoice to client", "due": "2027-01-01T16:30:00-05:00"}}, {"id": "more", "kind": "reply", "label": "What about tomorrow?", "params": {"text": "What about tomorrow?"}}]}
    ```
    """#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let client = self.client
        let url = request.url!
        let authorized = request.value(forHTTPHeaderField: "Authorization") == "Bearer ui-test-token"
        let mode = Self.mode
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { [self] in
            if mode == .unreachable {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            let status = authorized ? 200 : 401
            let body = try! JSONSerialization.data(withJSONObject: [
                "reply": mode == .twoActions ? Self.twoActionsBody : Self.replyBody, "model": "mock", "usage": ["input_tokens": 1, "output_tokens": 1],
            ])
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
#endif
