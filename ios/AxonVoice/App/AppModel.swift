import AVFoundation
import Foundation
import Network
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.brainbreaking.axon.voice", category: "turn")

/// The voice loop: listen, think (context + mesh turn), speak, then offer action cards.
///
/// Every flow (one listen-think-speak cycle, or one tapped follow-up) has an id. Any
/// user interruption or cancel bumps `flow`, and every async step re-checks its id after
/// each suspension, so a stale step can never change the phase, speak, or leave the
/// microphone or audio session running.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case idle, listening, thinking, speaking }

    enum Notice: Equatable {
        case offline            // no network path at all
        case unreachable        // network is up but the Mesh host is not (Tailscale off)
        case problem(String)    // anything else worth a banner
    }

    struct RecentTurn: Identifiable, Equatable {
        let id = UUID()
        var request: String
        var say: String
        var at: Date
    }

    // MARK: Observable state

    private(set) var phase: Phase = .idle
    private(set) var liveTranscript = ""
    private(set) var lastRequest: String?
    private(set) var reply: PAReply?
    private(set) var notice: Notice?
    private(set) var isNetworkOffline = false
    private(set) var recent: [RecentTurn] = []
    private(set) var thinkingSince: Date?
    /// Set by a deep link or widget launch: the screen invites a tap instead of listening.
    private(set) var promptToTalk = false
    var toast: String?
    var pendingConfirmation: PAAction?
    var composeRequest: MessageDraft?
    var safariURL: SafariTarget?
    var choice: RecipientChoice?

    /// True when the current listening session was started by a tap (it auto-stops on
    /// silence); false while the button is held.
    private(set) var tapMode = false

    // MARK: Dependencies

    let settings: AppSettings
    let listener: any SpeechListening
    let speaker: any SpeechSpeaking
    let client: any MeshTurnSending
    let context: ContextGatherer
    let actions: ActionPerformer
    let audio: any AudioSessionControlling

    @ObservationIgnored private var history = ConversationHistory()
    @ObservationIgnored private(set) var flow = 0
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var finishTask: Task<Void, Never>?
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var speakTask: Task<Void, Never>?
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var interruptionTask: Task<Void, Never>?
    @ObservationIgnored private var warnedAboutGitHubScopes = false
    @ObservationIgnored var silenceTimeout: Duration = .seconds(2)

    init(settings: AppSettings, listener: any SpeechListening, speaker: any SpeechSpeaking,
         client: any MeshTurnSending, context: ContextGatherer, actions: ActionPerformer,
         audio: any AudioSessionControlling) {
        self.settings = settings
        self.listener = listener
        self.speaker = speaker
        self.client = client
        self.context = context
        self.actions = actions
        self.audio = audio
        settings.onGitHubTokenChange = { [weak context] in context?.invalidateGitHub() }
    }

    /// Default follow-ups shown when there is no current reply (client-side `reply` actions).
    static let quickActions: [PAAction] = [
        PAAction(id: "quick-next", label: "What's next today?", kind: .reply(text: "What's next today?")),
        PAAction(id: "quick-reminders", label: "My reminders", kind: .reply(text: "What are my open reminders?")),
        PAAction(id: "quick-mesh", label: "Mesh status", kind: .reply(text: "What's the Mesh status on GitHub?")),
        PAAction(id: "quick-plan", label: "Plan my afternoon", kind: .reply(text: "Plan my afternoon.")),
    ]

    var visibleActions: [PAAction] {
        guard phase != .listening, phase != .thinking else { return [] }
        if let reply { return reply.actions }
        return Self.quickActions
    }

    // MARK: Monitoring

    func startMonitoring() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = Self.pathHandler { [weak self] satisfied in
            guard let self else { return }
            self.isNetworkOffline = !satisfied
            if satisfied, self.notice == .offline { self.notice = nil }
            if !satisfied { self.notice = .offline }
        }
        monitor.start(queue: DispatchQueue(label: "axon.voice.path"))
        pathMonitor = monitor

        // A call, Siri or an alarm interrupts the audio session: stop cleanly.
        interruptionTask = Task { [weak self] in
            for await began in Self.interruptions() {
                guard let self else { return }
                if began, self.phase == .listening || self.phase == .speaking { self.cancelAll() }
            }
        }
    }

    nonisolated private static func pathHandler(
        _ deliver: @escaping @MainActor (Bool) -> Void
    ) -> @Sendable (NWPath) -> Void {
        { path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in deliver(satisfied) }
        }
    }

    nonisolated private static func interruptions() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
            ) { note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                continuation.yield(raw == AVAudioSession.InterruptionType.began.rawValue)
            }
            nonisolated(unsafe) let token = observer
            continuation.onTermination = { _ in NotificationCenter.default.removeObserver(token) }
        }
    }

    // MARK: Mic

    /// Touch down on the mic.
    func micDown() {
        promptToTalk = false
        switch phase {
        case .idle, .speaking:
            // Tapping while speaking interrupts and listens again.
            startListening(tap: false)
        case .thinking:
            cancelAll()
        case .listening:
            break
        }
    }

    /// Touch up on the mic after `held` seconds.
    func micUp(held: TimeInterval) {
        guard phase == .listening else { return }
        if !tapMode && held < 0.45 {
            // A short tap: keep listening until tapped again or silence.
            tapMode = true
            armSilenceTimer()
        } else {
            finishListening()
        }
    }

    /// The press ended without a touch-up (system alert, call, Control Center). A hold in
    /// progress is abandoned; a tap-mode session keeps going.
    func micGestureCancelled() {
        if phase == .listening, !tapMode { cancelAll() }
    }

    /// VoiceOver activation and keyboard: a plain toggle.
    func micToggle() {
        promptToTalk = false
        switch phase {
        case .idle, .speaking: startListening(tap: true)
        case .listening: finishListening()
        case .thinking: cancelAll()
        }
    }

    /// The "Ask Mesh" App Intent (Siri, Shortcuts, the Action Button): the user's gesture
    /// was the invocation, so listening starts at once.
    func listenFromIntent() {
        switch phase {
        case .thinking, .listening: return
        case .idle, .speaking: startListening(tap: true)
        }
    }

    /// A deep link or the widget: no listening without a tap in the app.
    func promptFromLink() {
        guard phase == .idle || phase == .speaking else { return }
        if phase == .speaking { cancelAll() }
        // A fresh invitation: the previous answer and its cards are cleared.
        reply = nil
        lastRequest = nil
        liveTranscript = ""
        promptToTalk = true
    }

    /// Replaces whatever is running with a new flow, without touching the audio session.
    private func beginFlow() -> Int {
        flow += 1
        silenceTask?.cancel()
        startTask?.cancel()
        finishTask?.cancel()
        turnTask?.cancel()
        speakTask?.cancel()
        if phase == .listening { listener.cancel() }
        if phase == .speaking { speaker.stop() }
        thinkingSince = nil
        return flow
    }

    /// Stops everything (mic, request, speech) and releases the audio session.
    func cancelAll() {
        _ = beginFlow()
        listener.cancel()
        speaker.stop()
        phase = .idle
        audio.deactivate()
    }

    private func startListening(tap: Bool) {
        let id = beginFlow()
        notice = isNetworkOffline ? .offline : nil
        tapMode = tap
        liveTranscript = ""
        phase = .listening
        startTask = Task { [weak self] in
            guard let self else { return }
            do throws(ListenError) {
                try await listener.start(locale: settings.speechLocale) { [weak self] text in
                    guard let self, self.flow == id, self.phase == .listening else { return }
                    self.liveTranscript = text
                    if self.tapMode { self.armSilenceTimer() }
                }
            } catch {
                guard flow == id else { return }
                // A cancel that came through cancelAll() already ended the flow and released
                // the session; only a cancel from elsewhere still needs cleaning up here.
                if error == .cancelled {
                    guard phase == .listening else { return }
                    phase = .idle
                    audio.deactivate()
                    return
                }
                phase = .idle
                notice = .problem(error.message)
                speak(error.message, flow: id)
                return
            }
            // Cancelled or replaced while the mic was starting: make sure it stops.
            guard flow == id, phase == .listening else {
                if phase != .listening { listener.cancel() }
                return
            }
            if tapMode { armSilenceTimer(initial: true) }
        }
    }

    private func armSilenceTimer(initial: Bool = false) {
        silenceTask?.cancel()
        let id = flow
        let timeout = initial ? silenceTimeout * 3 : silenceTimeout
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.flow == id, self.phase == .listening, self.tapMode else { return }
            self.finishListening()
        }
    }

    func finishListening() {
        guard phase == .listening else { return }
        silenceTask?.cancel()
        let id = flow
        phase = .thinking
        thinkingSince = Date()
        finishTask = Task { [weak self] in
            guard let self else { return }
            let final = await listener.stop()
            guard flow == id, !Task.isCancelled else { return }
            let text = final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? liveTranscript : final
            liveTranscript = text
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                phase = .idle
                thinkingSince = nil
                audio.deactivate()
                return
            }
            send(text)
        }
    }

    // MARK: Turns

    /// Sends a request (spoken, typed, or a tapped `reply` action) and speaks the answer.
    func send(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        promptToTalk = false
        let id = beginFlow()
        lastRequest = request
        liveTranscript = request
        reply = nil
        phase = .thinking
        thinkingSince = Date()
        turnTask = Task { [weak self] in await self?.runTurn(request, flow: id) }
    }

    private func runTurn(_ request: String, flow id: Int) async {
        let snapshot = await context.snapshot(for: request)
        guard flow == id, !Task.isCancelled else { return }
        if context.githubTokenTooBroad, !warnedAboutGitHubScopes {
            warnedAboutGitHubScopes = true
            toast = "Your GitHub token can write to repos. Use a fine-grained read-only token."
        }
        let message = ContextBuilder.build(request: request, context: snapshot)
        let outgoing = history.outgoing(newUserMessage: message)

        let result: Result<MeshClient.Response, MeshClient.Failure>
        do {
            let token = settings.token(.meshToken) ?? ""
            result = .success(try await client.send(messages: outgoing, baseURL: settings.baseURL, token: token))
        } catch {
            result = .failure(error)
        }
        guard flow == id, !Task.isCancelled else { return }
        thinkingSince = nil

        switch result {
        case .success(let response):
            notice = isNetworkOffline ? .offline : nil
            let parsed: PAReply
            do {
                parsed = try ReplyValidator.validate(response.reply)
                history.record(request: request, reply: response.reply)
            } catch {
                log.error("invalid pa-reply: \(String(describing: error), privacy: .private)")
                parsed = .fallback
            }
            reply = parsed
            recent.insert(RecentTurn(request: request, say: parsed.say, at: Date()), at: 0)
            if recent.count > ConversationHistory.maxTurns { recent.removeLast(recent.count - ConversationHistory.maxTurns) }
            speak(parsed.say, flow: id)
        case .failure(.cancelled):
            phase = .idle
            audio.deactivate()
        case .failure(let failure):
            log.error("turn failed: \(failure.caseName, privacy: .public)")
            notice = failure == .offline ? (isNetworkOffline ? .offline : .unreachable) : .problem(failure.spoken)
            reply = PAReply(say: failure.spoken, show: nil, actions: [
                PAAction(id: "retry", label: "Try again", kind: .reply(text: request)),
            ])
            speak(failure.spoken, flow: id)
        }
    }

    /// Speaks `text` for flow `id`; ends in `.idle` with the audio session released,
    /// unless the flow was replaced in the meantime.
    private func speak(_ text: String, flow id: Int) {
        guard flow == id else { return }
        guard settings.speakReplies else {
            phase = .idle
            audio.deactivate()
            return
        }
        phase = .speaking
        speakTask = Task { [weak self] in
            // A cancel or a new flow between `phase = .speaking` and this task's first
            // run must not start the utterance.
            guard let self, flow == id, !Task.isCancelled else { return }
            await speaker.speak(text, preferredLanguage: settings.speechLocale.identifier(.bcp47))
            guard flow == id else { return }
            phase = .idle
            audio.deactivate()
        }
    }

    func stopSpeaking() {
        if phase == .speaking { cancelAll() }
    }

    /// Forgets the conversation (the history sent as context and the recent list).
    func resetConversation() {
        history.clear()
        recent.removeAll()
        reply = nil
        lastRequest = nil
        liveTranscript = ""
    }

    /// Messages sent as context on the next turn (for tests).
    var historyCount: Int { history.messages.count }

    // MARK: Actions (nothing runs without a tap)

    func tap(_ action: PAAction) {
        switch action.kind {
        case .reply(let text):
            send(text)
        case .openURL(let url):
            stopSpeaking()
            safariURL = SafariTarget(url: url)
        case .openPR(let repo, let number):
            stopSpeaking()
            if let url = PAAction.Kind.pullRequestURL(repo: repo, number: number) { safariURL = SafariTarget(url: url) }
        case .createReminder, .createEvent, .copy:
            stopSpeaking()
            pendingConfirmation = action
        case .composeMessage(let to, let body):
            stopSpeaking()
            Task { await resolveAndCompose(to: to, body: body) }
        case .call(let to):
            stopSpeaking()
            Task { await resolveAndCall(to: to) }
        }
    }

    func confirm(_ action: PAAction) async {
        pendingConfirmation = nil
        do {
            switch action.kind {
            case .createReminder(let title, let due, let notes):
                try await actions.addReminder(title: title, due: due, notes: notes)
                toast = "Reminder added"
            case .createEvent(let title, let start, let end, let location, let notes):
                try await actions.addEvent(title: title, start: start, end: end, location: location, notes: notes)
                toast = "Event added"
            case .copy(let text):
                actions.copy(text)
                toast = "Copied"
            default:
                break
            }
        } catch {
            toast = error.localizedDescription
        }
    }

    private func resolveAndCompose(to: String, body: String) async {
        let candidates = await actions.recipients(for: to, forMessage: true)
        switch candidates.count {
        case 0:
            toast = "I couldn't find \(to) in Contacts."
        case 1:
            presentComposer(recipient: candidates[0].value, body: body)
        default:
            choice = RecipientChoice(name: to, candidates: candidates, purpose: .message(body: body))
        }
    }

    private func resolveAndCall(to: String) async {
        let candidates = await actions.recipients(for: to, forMessage: false)
        switch candidates.count {
        case 0: toast = "I couldn't find a number for \(to)."
        case 1: actions.call(candidates[0].value)
        default: choice = RecipientChoice(name: to, candidates: candidates, purpose: .call)
        }
    }

    func choose(_ candidate: Recipient, for choice: RecipientChoice) {
        self.choice = nil
        switch choice.purpose {
        case .call: actions.call(candidate.value)
        case .message(let body): presentComposer(recipient: candidate.value, body: body)
        }
    }

    private func presentComposer(recipient: String, body: String) {
        if actions.canSendText {
            composeRequest = MessageDraft(recipient: recipient, body: body)
        } else {
            toast = "Messages isn't available on this device."
        }
    }
}

struct MessageDraft: Identifiable, Equatable {
    let id = UUID()
    var recipient: String
    var body: String
}

struct SafariTarget: Identifiable, Equatable {
    let id = UUID()
    var url: URL
}

struct RecipientChoice: Identifiable, Equatable {
    enum Purpose: Equatable { case call, message(body: String) }
    let id = UUID()
    var name: String
    var candidates: [Recipient]
    var purpose: Purpose
}

extension MeshClient.Failure {
    /// The case name only, safe to log publicly.
    var caseName: String {
        switch self {
        case .notConfigured: "notConfigured"
        case .invalidBaseURL: "invalidBaseURL"
        case .tls: "tls"
        case .offline: "offline"
        case .timeout: "timeout"
        case .unauthorized: "unauthorized"
        case .http(let code): "http_\(code)"
        case .badResponse: "badResponse"
        case .cancelled: "cancelled"
        }
    }
}
