import Foundation
import Testing
@testable import AxonVoice

// MARK: - Fakes

/// A listener whose start and stop wait for the test. With `honorsCancel`, a pending start
/// throws `.cancelled` when cancelled (like `SystemSpeechListener`); without it, it
/// ignores the cancel and finishes anyway (the worst case), so the model must stop it.
@MainActor
final class GatedListener: SpeechListening {
    var transcript = "what's on my plate"
    private(set) var recording = false
    private(set) var startCount = 0
    private(set) var cancelCount = 0
    var gateStart = false
    var gateStop = false
    var honorsCancel = false
    /// With `honorsCancel`, a cancelled pending start waits for `releaseStart()` before
    /// throwing, so a test can start a newer session first.
    var deferCancelledStarts = false
    private var nextStart = 0
    private var cancelledStarts: Set<Int> = []
    private var pendingStarts: Set<Int> = []
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []

    func start(locale: Locale, onPartial: @escaping @MainActor (String) -> Void) async throws(ListenError) {
        startCount += 1
        nextStart += 1
        let call = nextStart
        if gateStart {
            pendingStarts.insert(call)
            await withCheckedContinuation { startWaiters.append($0) }
            pendingStarts.remove(call)
        }
        if honorsCancel && cancelledStarts.contains(call) { throw .cancelled }
        recording = true
        onPartial(transcript)
    }

    func stop() async -> String {
        if gateStop { await withCheckedContinuation { stopWaiters.append($0) } }
        recording = false
        return transcript
    }

    func cancel() {
        cancelCount += 1
        recording = false
        cancelledStarts.formUnion(pendingStarts)
        if honorsCancel && !deferCancelledStarts && !startWaiters.isEmpty { releaseStart() }
    }

    func releaseStart() { startWaiters.forEach { $0.resume() }; startWaiters.removeAll() }
    func releaseStop() { stopWaiters.forEach { $0.resume() }; stopWaiters.removeAll() }
}

@MainActor
final class GatedSpeaker: SpeechSpeaking {
    private(set) var spoken: [String] = []
    private(set) var stopCount = 0
    /// When true, `stop()` leaves utterances waiting, like a late didCancel callback.
    var deferStops = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var pending: Int { waiters.count }

    func speak(_ text: String, preferredLanguage: String) async {
        spoken.append(text)
        await withCheckedContinuation { waiters.append($0) }
    }

    func stop() {
        stopCount += 1
        if !deferStops { finishAll() }
    }

    /// Ends the newest utterance.
    func finish() {
        guard let last = waiters.popLast() else { return }
        last.resume()
    }

    /// Ends the oldest utterance (a stale one, when stops were deferred).
    func finishOldest() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().resume()
    }

    func finishAll() {
        let all = waiters
        waiters.removeAll()
        all.forEach { $0.resume() }
    }
}

final class FakeClient: MeshTurnSending, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }
    let result: Result<MeshClient.Response, MeshClient.Failure>
    let delay: Duration

    init(reply: String = "```pa-reply\n{\"say\": \"You're free after three.\"}\n```", delay: Duration = .zero) {
        result = .success(MeshClient.Response(reply: reply, model: nil))
        self.delay = delay
    }

    init(failure: MeshClient.Failure) {
        result = .failure(failure)
        delay = .zero
    }

    func send(messages: [ChatMessage], baseURL: String, token: String) async throws(MeshClient.Failure) -> MeshClient.Response {
        lock.withLock { _calls += 1 }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return try result.get()
    }
}

@MainActor
final class RecordingAudio: AudioSessionControlling {
    private(set) var deactivations = 0
    func deactivate() { deactivations += 1 }
}

/// Cancels the model from a main-actor task queued as its phase becomes `.speaking`.
/// `onChange` fires just before the change, so that task runs before the speak task
/// that `speak` creates right after setting the phase.
@MainActor
final class CancelOnSpeaking {
    let model: AppModel
    private(set) var fired = false
    init(_ model: AppModel) { self.model = model }

    func arm() {
        withObservationTracking { _ = model.phase } onChange: {
            Task { @MainActor in
                if self.model.phase == .speaking {
                    self.model.cancelAll()
                    self.fired = true
                } else {
                    self.arm()
                }
            }
        }
    }
}

@MainActor
struct Harness {
    let model: AppModel
    let listener = GatedListener()
    let speaker = GatedSpeaker()
    let audio = RecordingAudio()
    let client: FakeClient

    init(client: FakeClient = FakeClient(), speak: Bool = true) {
        self.client = client
        let defaults = UserDefaults(suiteName: "app-model-tests-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults, secrets: MemoryStore([.meshToken: "t"]))
        settings.baseURL = "https://mesh.example.test"
        settings.useCalendar = false
        settings.useReminders = false
        settings.useGitHub = false
        settings.speakReplies = speak
        model = AppModel(settings: settings, listener: listener, speaker: speaker, client: client,
                         context: ContextGatherer(settings: settings, eventKit: nil, github: nil),
                         actions: ActionPerformer(eventKit: nil), audio: audio)
        model.silenceTimeout = .seconds(60)
    }
}

/// Polls until `condition` holds, letting tasks run; records a failure after 2 seconds.
@MainActor
func eventually(
    _ condition: @MainActor () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    if !condition() { Issue.record("condition not met within 2s", sourceLocation: sourceLocation) }
}

/// Lets pending tasks run for a moment.
@MainActor
func settle() async {
    try? await Task.sleep(for: .milliseconds(150))
}

// MARK: - Tests

@Suite("Voice loop state machine")
@MainActor
struct AppModelTests {
    @Test func happyPathListensThinksSpeaksAndReleasesAudio() async {
        let h = Harness()
        h.model.micToggle()
        #expect(h.model.phase == .listening)
        await eventually { h.listener.recording }
        #expect(h.model.liveTranscript == "what's on my plate")

        h.model.micToggle()   // send
        // `.speaking` is set before the speak task calls the speaker, so wait for both.
        await eventually { h.model.phase == .speaking && h.speaker.spoken.count == 1 }
        #expect(h.client.calls == 1)
        #expect(h.speaker.spoken == ["You're free after three."])
        #expect(h.model.historyCount == 2)
        #expect(!h.listener.recording)

        h.speaker.finish()
        await eventually { h.model.phase == .idle }
        #expect(h.model.phase == .idle)
        #expect(h.audio.deactivations == 1)
        #expect(h.model.reply?.say == "You're free after three.")
    }

    @Test func cancelDuringStartReleasesAudioExactlyOnce() async {
        let h = Harness()
        h.listener.gateStart = true
        h.listener.honorsCancel = true
        h.model.micToggle()
        await eventually { h.listener.startCount == 1 }
        h.model.cancelAll()
        await settle()
        #expect(h.model.phase == .idle)
        #expect(!h.listener.recording)
        #expect(h.client.calls == 0)
        #expect(h.audio.deactivations == 1)
    }

    /// An old start that only throws `.cancelled` after a newer start is recording must not
    /// release the audio session or stop the new session.
    @Test func staleCancelledStartQueuesNoDeactivation() async {
        let h = Harness()
        h.listener.gateStart = true
        h.listener.honorsCancel = true
        h.listener.deferCancelledStarts = true
        h.model.micToggle()                       // start A, pending
        await eventually { h.listener.startCount == 1 }
        h.model.cancelAll()                       // A is cancelled but hasn't returned yet
        #expect(h.audio.deactivations == 1)

        h.listener.gateStart = false
        h.model.micToggle()                       // start B activates and records
        await eventually { h.listener.recording }
        #expect(h.model.phase == .listening)

        h.listener.releaseStart()                 // A finally throws .cancelled
        await settle()
        #expect(h.audio.deactivations == 1)       // nothing queued by the stale start
        #expect(h.listener.recording)
        #expect(h.model.phase == .listening)
    }

    @Test func startThatIgnoresCancelIsStoppedAfterwards() async {
        let h = Harness()
        h.listener.gateStart = true
        h.model.micToggle()
        await eventually { h.listener.startCount == 1 }
        h.model.cancelAll()
        #expect(h.model.phase == .idle)

        h.listener.releaseStart()   // the start finishes after the cancel
        await settle()
        #expect(!h.listener.recording)
        #expect(h.model.phase == .idle)
        #expect(h.client.calls == 0)
        #expect(h.audio.deactivations == 1)
        #expect(h.listener.cancelCount >= 2)   // once by cancelAll, once after the late start
    }

    /// Only the flow id stops a stale speak task here: when the old utterance finally
    /// ends, the phase is `.speaking` again for the new reply, so a phase check alone
    /// would let it end the new flow and release the session mid-speech.
    @Test func staleSpeechCannotEndTheNewFlow() async {
        let h = Harness()
        h.speaker.deferStops = true
        h.model.send("first")
        await eventually { h.model.phase == .speaking }
        h.model.tap(PAAction(id: "r", label: "More", kind: .reply(text: "second")))
        await eventually { h.speaker.spoken.count == 2 }
        #expect(h.model.phase == .speaking)
        #expect(h.speaker.pending == 2)

        h.speaker.finishOldest()   // the first reply's utterance ends late
        await settle()
        #expect(h.model.phase == .speaking)
        #expect(h.audio.deactivations == 0)

        h.speaker.finish()
        await eventually { h.model.phase == .idle }
        #expect(h.audio.deactivations == 1)
    }

    @Test func holdAbandonedByTheSystemStopsTheMic() async {
        let h = Harness()
        h.model.micDown()           // a hold, not a tap
        await eventually { h.listener.recording }
        h.model.micGestureCancelled()
        #expect(h.model.phase == .idle)
        #expect(!h.listener.recording)
        await settle()
        #expect(h.client.calls == 0)
    }

    @Test func tapModeSurvivesAGestureCancel() async {
        let h = Harness()
        h.model.micDown()
        h.model.micUp(held: 0.1)    // a short tap: keep listening
        await eventually { h.listener.recording }
        h.model.micGestureCancelled()
        #expect(h.model.phase == .listening)
        #expect(h.model.tapMode)
    }

    @Test func cancelDuringFinalisationSendsNothing() async {
        let h = Harness()
        h.listener.gateStop = true
        h.model.micToggle()
        await eventually { h.listener.recording }
        h.model.micToggle()         // finish: the stop waits
        #expect(h.model.phase == .thinking)
        h.model.micDown()           // tap while thinking cancels
        #expect(h.model.phase == .idle)

        h.listener.releaseStop()
        await settle()
        #expect(h.client.calls == 0)
        #expect(h.model.phase == .idle)
        #expect(h.speaker.spoken.isEmpty)
    }

    @Test func cancelDuringThinkingDropsTheReply() async {
        let h = Harness(client: FakeClient(delay: .milliseconds(300)))
        h.model.send("plan my afternoon")
        #expect(h.model.phase == .thinking)
        await eventually { h.client.calls == 1 }
        h.model.cancelAll()
        try? await Task.sleep(for: .milliseconds(500))
        #expect(h.model.phase == .idle)
        #expect(h.model.reply == nil)
        #expect(h.speaker.spoken.isEmpty)
        #expect(h.model.historyCount == 0)
        #expect(h.audio.deactivations == 1)
    }

    @Test func cancelDuringSpeakingStopsAndReleasesAudio() async {
        let h = Harness()
        h.model.send("hi")
        await eventually { h.model.phase == .speaking && h.speaker.spoken.count == 1 }
        h.model.cancelAll()
        #expect(h.model.phase == .idle)
        #expect(h.speaker.stopCount >= 1)
        #expect(h.audio.deactivations == 1)
        await settle()
        // The finished speak task must not touch the phase or the session again.
        #expect(h.model.phase == .idle)
        #expect(h.audio.deactivations == 1)
    }

    @Test func tappingWhileSpeakingInterruptsAndListens() async {
        let h = Harness()
        h.model.send("hi")
        await eventually { h.model.phase == .speaking && h.speaker.spoken.count == 1 }
        let before = h.audio.deactivations
        h.model.micDown()
        #expect(h.model.phase == .listening)
        #expect(h.speaker.stopCount >= 1)
        await eventually { h.listener.recording }
        await settle()
        // The interrupted speech neither resets the phase nor releases the mic's session.
        #expect(h.model.phase == .listening)
        #expect(h.audio.deactivations == before)
    }

    @Test func replyCardReplacesTheCurrentSpeech() async {
        let h = Harness()
        h.model.send("first")
        await eventually { h.model.phase == .speaking }
        h.model.tap(PAAction(id: "r", label: "More", kind: .reply(text: "second")))
        await eventually { h.client.calls == 2 && h.speaker.spoken.count == 2 }
        #expect(h.model.phase == .speaking)
        #expect(h.model.lastRequest == "second")
        #expect(h.model.historyCount == 4)
    }

    /// A cancel that lands after `.speaking` is set but before the speak task first runs
    /// must not start the utterance.
    @Test func cancelBeforeTheSpeakTaskRunsSpeaksNothing() async {
        let h = Harness()
        let trap = CancelOnSpeaking(h.model)
        trap.arm()
        h.model.send("hi")
        await eventually { trap.fired }
        await settle()
        #expect(h.client.calls == 1)
        #expect(h.speaker.spoken.isEmpty)
        #expect(h.model.phase == .idle)
        #expect(h.audio.deactivations == 1)
    }

    @Test func invalidReplySpeaksTheFallbackAndKeepsNoHistory() async {
        let h = Harness(client: FakeClient(reply: "Done! I added it."))
        h.model.send("add milk")
        await eventually { h.model.phase == .speaking && h.speaker.spoken.count == 1 }
        #expect(h.speaker.spoken == [PAReply.fallbackSentence])
        #expect(h.model.reply?.actions.isEmpty == true)
        #expect(h.model.historyCount == 0)
    }

    @Test func networkFailureShowsUnreachableAndARetryCard() async {
        let h = Harness(client: FakeClient(failure: .offline))
        h.model.send("status")
        await eventually { h.model.phase == .speaking && h.speaker.spoken.count == 1 }
        #expect(h.model.notice == .unreachable)
        #expect(h.model.reply?.actions.map(\.id) == ["retry"])
        h.speaker.finish()
        await eventually { h.model.phase == .idle }
        #expect(h.audio.deactivations == 1)
    }

    @Test func withSpeechOffTheFlowEndsIdleAndReleasesAudio() async {
        let h = Harness(speak: false)
        h.model.send("hi")
        await eventually { h.model.phase == .idle && h.model.reply != nil }
        #expect(h.speaker.spoken.isEmpty)
        #expect(h.audio.deactivations == 1)
    }

    @Test func emptyTranscriptEndsQuietly() async {
        let h = Harness()
        h.listener.transcript = "   "
        h.model.micToggle()
        await eventually { h.listener.recording }
        h.model.micToggle()
        await eventually { h.model.phase == .idle }
        #expect(h.client.calls == 0)
        #expect(h.audio.deactivations == 1)
    }

    @Test func deepLinkOnlyInvitesATap() async {
        let h = Harness()
        h.model.promptFromLink()
        await settle()
        #expect(h.model.promptToTalk)
        #expect(h.model.phase == .idle)
        #expect(h.listener.startCount == 0)
        h.model.micToggle()
        #expect(!h.model.promptToTalk)
        #expect(h.model.phase == .listening)
    }

    @Test func intentListensAtOnce() async {
        let h = Harness()
        h.model.listenFromIntent()
        #expect(h.model.phase == .listening)
        await eventually { h.listener.startCount == 1 }
    }

    @Test func quickMeshActionAsksOnlyForGitHub() {
        let mesh = AppModel.quickActions.first { $0.id == "quick-mesh" }!
        guard case .reply(let text) = mesh.kind else { Issue.record("not a reply"); return }
        #expect(ContextNeeds.detect(in: text) == [.github])
    }
}
