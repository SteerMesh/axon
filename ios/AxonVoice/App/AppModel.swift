import Foundation
import Network
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.brainbreaking.axon.voice", category: "turn")

/// The voice loop: listen, think (context + mesh turn), speak, then offer action cards.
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
    var toast: String?
    var pendingConfirmation: PAAction?
    var composeRequest: MessageDraft?
    var choice: RecipientChoice?

    /// True when the current listening session was started by a tap (it auto-stops on
    /// silence); false while the button is held.
    private(set) var tapMode = false

    // MARK: Dependencies

    let settings: AppSettings
    let listener: any SpeechListening
    let speaker: any SpeechSpeaking
    let client: MeshClient
    let context: ContextGatherer
    let actions: ActionPerformer

    @ObservationIgnored private var history = ConversationHistory()
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var listenGeneration = 0
    @ObservationIgnored var silenceTimeout: Duration = .seconds(2)

    init(settings: AppSettings, listener: any SpeechListening, speaker: any SpeechSpeaking,
         client: MeshClient, context: ContextGatherer, actions: ActionPerformer) {
        self.settings = settings
        self.listener = listener
        self.speaker = speaker
        self.client = client
        self.context = context
        self.actions = actions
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

    // MARK: Network path

    func startMonitoringNetwork() {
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
    }

    nonisolated private static func pathHandler(
        _ deliver: @escaping @MainActor (Bool) -> Void
    ) -> @Sendable (NWPath) -> Void {
        { path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in deliver(satisfied) }
        }
    }

    // MARK: Mic

    /// Touch down on the mic.
    func micDown() {
        switch phase {
        case .idle:
            startListening(tap: false)
        case .speaking:
            // Tapping while speaking interrupts and listens again.
            speaker.stop()
            startListening(tap: false)
        case .thinking:
            cancelTurn()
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

    /// VoiceOver activation and keyboard: a plain toggle.
    func micToggle() {
        switch phase {
        case .idle: startListening(tap: true)
        case .listening: finishListening()
        case .speaking: speaker.stop(); startListening(tap: true)
        case .thinking: cancelTurn()
        }
    }

    /// Siri, Shortcuts, the Action Button and the widget open the app straight into listening.
    func listenFromLaunch() {
        if phase == .speaking { speaker.stop() }
        if phase == .thinking { return }
        if phase != .listening { startListening(tap: true) }
    }

    private func startListening(tap: Bool) {
        turnTask?.cancel()
        notice = isNetworkOffline ? .offline : nil
        tapMode = tap
        liveTranscript = ""
        phase = .listening
        listenGeneration += 1
        let generation = listenGeneration
        Task { [weak self] in
            guard let self else { return }
            do throws(ListenError) {
                try await listener.start(locale: settings.speechLocale) { [weak self] text in
                    guard let self, self.listenGeneration == generation, self.phase == .listening else { return }
                    self.liveTranscript = text
                    if self.tapMode { self.armSilenceTimer() }
                }
                if tap { armSilenceTimer(initial: true) }
            } catch {
                guard listenGeneration == generation else { return }
                phase = .idle
                notice = .problem(error.message)
                await speakIfEnabled(error.message)
            }
        }
    }

    private func armSilenceTimer(initial: Bool = false) {
        silenceTask?.cancel()
        let timeout = initial ? silenceTimeout * 3 : silenceTimeout
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.phase == .listening, self.tapMode else { return }
            self.finishListening()
        }
    }

    func finishListening() {
        guard phase == .listening else { return }
        silenceTask?.cancel()
        listenGeneration += 1
        phase = .thinking
        thinkingSince = Date()
        Task {
            let final = await listener.stop()
            let text = final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? liveTranscript : final
            liveTranscript = text
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                phase = .idle
                thinkingSince = nil
                AudioSessionController.deactivate()
                return
            }
            send(text)
        }
    }

    func cancelListening() {
        silenceTask?.cancel()
        listenGeneration += 1
        listener.cancel()
        phase = .idle
        AudioSessionController.deactivate()
    }

    // MARK: Turns

    /// Sends a request (spoken, typed, or a tapped `reply` action) and speaks the answer.
    func send(_ text: String) {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        if phase == .speaking { speaker.stop() }
        if phase == .listening { cancelListening() }
        turnTask?.cancel()
        lastRequest = request
        liveTranscript = request
        reply = nil
        phase = .thinking
        thinkingSince = Date()
        turnTask = Task { await runTurn(request) }
    }

    func cancelTurn() {
        turnTask?.cancel()
        turnTask = nil
        phase = .idle
        thinkingSince = nil
    }

    private func runTurn(_ request: String) async {
        let snapshot = await context.snapshot(for: request)
        let message = ContextBuilder.build(request: request, context: snapshot)
        let outgoing = history.outgoing(newUserMessage: message)
        guard !Task.isCancelled else { return }

        let result: Result<MeshClient.Response, MeshClient.Failure>
        do {
            let token = settings.token(.meshToken) ?? ""
            result = .success(try await client.send(messages: outgoing, baseURL: settings.baseURL, token: token))
        } catch {
            result = .failure(error)
        }
        guard !Task.isCancelled else { return }
        thinkingSince = nil

        switch result {
        case .success(let response):
            notice = isNetworkOffline ? .offline : nil
            let parsed: PAReply
            do {
                parsed = try ReplyValidator.validate(response.reply)
                history.record(request: request, reply: response.reply)
            } catch {
                log.error("invalid pa-reply: \(String(describing: error), privacy: .public)")
                parsed = .fallback
            }
            show(parsed, for: request)
        case .failure(.cancelled):
            phase = .idle
        case .failure(let failure):
            log.error("turn failed: \(String(describing: failure), privacy: .public)")
            switch failure {
            case .offline: notice = isNetworkOffline ? .offline : .unreachable
            case .notConfigured, .invalidBaseURL, .unauthorized: notice = .problem(failure.spoken)
            default: notice = .problem(failure.spoken)
            }
            reply = PAReply(say: failure.spoken, show: nil, actions: [
                PAAction(id: "retry", label: "Try again", kind: .reply(text: request)),
            ])
            phase = .idle
            await speakIfEnabled(failure.spoken)
        }
    }

    private func show(_ parsed: PAReply, for request: String) {
        reply = parsed
        recent.insert(RecentTurn(request: request, say: parsed.say, at: Date()), at: 0)
        if recent.count > ConversationHistory.maxTurns { recent.removeLast(recent.count - ConversationHistory.maxTurns) }
        Task { await speakIfEnabled(parsed.say) }
    }

    private func speakIfEnabled(_ text: String) async {
        guard settings.speakReplies else { phase = .idle; return }
        phase = .speaking
        await speaker.speak(text, preferredLanguage: settings.speechLocale.identifier(.bcp47))
        if phase == .speaking {
            phase = .idle
            AudioSessionController.deactivate()
        }
    }

    func stopSpeaking() {
        speaker.stop()
        if phase == .speaking {
            phase = .idle
            AudioSessionController.deactivate()
        }
    }

    /// Forgets the conversation (the history sent as context and the recent list).
    func resetConversation() {
        history.clear()
        recent.removeAll()
        reply = nil
        lastRequest = nil
        liveTranscript = ""
    }

    // MARK: Actions (nothing runs without a tap)

    func tap(_ action: PAAction) {
        switch action.kind {
        case .reply(let text):
            send(text)
        case .copy(let text):
            actions.copy(text)
            toast = "Copied"
        case .openURL(let url):
            actions.open(url)
        case .openPR(let repo, let number):
            if let url = PAAction.Kind.pullRequestURL(repo: repo, number: number) { actions.open(url) }
        case .createReminder, .createEvent:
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
            actions.copy(body)
            toast = "Messages isn't available here. The message was copied."
        }
    }
}

struct MessageDraft: Identifiable, Equatable {
    let id = UUID()
    var recipient: String
    var body: String
}

struct RecipientChoice: Identifiable, Equatable {
    enum Purpose: Equatable { case call, message(body: String) }
    let id = UUID()
    var name: String
    var candidates: [Recipient]
    var purpose: Purpose
}
