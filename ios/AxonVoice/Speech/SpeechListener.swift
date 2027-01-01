import AVFoundation
import Speech
import os

/// Turns the user's voice into text, on device only.
@MainActor
protocol SpeechListening: AnyObject {
    /// Starts listening; `onPartial` receives the growing transcript.
    func start(locale: Locale, onPartial: @escaping @MainActor (String) -> Void) async throws(ListenError)
    /// Stops and returns the final transcript.
    func stop() async -> String
    /// Stops at once, including a `start` still in progress (which then throws `.cancelled`).
    func cancel()
}

enum ListenError: Error, Equatable {
    case speechDenied
    case microphoneDenied
    case unavailable(String)
    case cancelled

    var message: String {
        switch self {
        case .speechDenied: "Speech recognition is off for Mesh. Turn it on in Settings."
        case .microphoneDenied: "The microphone is off for Mesh. Turn it on in Settings."
        case .unavailable(let why): why
        case .cancelled: "Cancelled."
        }
    }
}

private let log = Logger(subsystem: "com.brainbreaking.axon.voice", category: "speech")

/// Chooses the iOS 26 `SpeechAnalyzer` when the locale's on-device model is installed,
/// otherwise `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true` (and asks the
/// system to download the SpeechAnalyzer model for next time).
@MainActor
final class SystemSpeechListener: SpeechListening {
    private var engine: (any ListenEngine)?
    /// Bumped by every start, stop and cancel; a start that sees a newer value aborts.
    private var generation = 0

    private func check(_ id: Int) throws(ListenError) {
        guard id == generation, !Task.isCancelled else { throw .cancelled }
    }

    func start(locale: Locale, onPartial: @escaping @MainActor (String) -> Void) async throws(ListenError) {
        cancel()
        let id = generation
        try await Self.requestPermissions()
        try check(id)
        do {
            try AudioSessionController.activateForListening()
        } catch {
            throw .unavailable("The microphone is busy. Try again.")
        }
        do {
            try await startEngine(id: id, locale: locale, onPartial: onPartial)
        } catch {
            // Aborted after the session was activated: release it, since the caller that
            // cancelled has already done its own cleanup.
            if error == .cancelled { AudioSessionController.deactivate() }
            throw error
        }
    }

    private func startEngine(id: Int, locale: Locale,
                             onPartial: @escaping @MainActor (String) -> Void) async throws(ListenError) {

        if let analyzerLocale = await AnalyzerEngine.installedLocale(for: locale) {
            try check(id)
            let analyzer = AnalyzerEngine()
            engine = analyzer   // so cancel() during start tears it down
            do {
                try await analyzer.start(locale: analyzerLocale, onPartial: onPartial)
                try check(id)
                log.info("listening with SpeechAnalyzer")
                return
            } catch let error as ListenError where error == .cancelled {
                analyzer.cancel()
                throw .cancelled
            } catch {
                log.error("SpeechAnalyzer failed, falling back: \(String(describing: error), privacy: .private)")
                analyzer.cancel()
                if engine === analyzer { engine = nil }
                try check(id)
            }
        } else {
            AnalyzerEngine.requestModelDownload(for: locale)
            try check(id)
        }

        let recognizer = RecognizerEngine()
        try recognizer.start(locale: locale, onPartial: onPartial)
        engine = recognizer
        log.info("listening with SFSpeechRecognizer (on device)")
    }

    func stop() async -> String {
        generation += 1
        guard let engine else { return "" }
        self.engine = nil
        return await engine.stopAndFinish()
    }

    func cancel() {
        generation += 1
        engine?.cancel()
        engine = nil
    }

    static func requestPermissions() async throws(ListenError) {
        let speech = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard speech == .authorized else { throw .speechDenied }
        guard await AVAudioApplication.requestRecordPermission() else { throw .microphoneDenied }
    }
}

@MainActor
private protocol ListenEngine: AnyObject {
    func stopAndFinish() async -> String
    func cancel()
}

// MARK: - Microphone capture

/// Owns the AVAudioEngine tap. The tap block runs on the audio thread, so it is built in
/// a nonisolated context and only touches this lock-free, Sendable sink.
private final class MicrophoneCapture: @unchecked Sendable {
    let engine = AVAudioEngine()

    nonisolated func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw ListenError.unavailable("No microphone is available.")
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in sink(buffer) }
        engine.prepare()
        try engine.start()
    }

    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

// MARK: - SFSpeechRecognizer

@MainActor
private final class RecognizerEngine: ListenEngine {
    private let capture = MicrophoneCapture()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var isDone = false

    func start(locale: Locale, onPartial: @escaping @MainActor (String) -> Void) throws(ListenError) {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            throw .unavailable("Speech recognition isn't available right now.")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw .unavailable("On-device speech isn't installed for this language. Turn on Dictation in Settings, General, Keyboard.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        self.request = request

        task = recognizer.recognitionTask(with: request, resultHandler: Self.handler { [weak self] text, final in
            guard let self else { return }
            if let text { self.latest = text; onPartial(text) }
            if final { self.markDone() }
        })
        do {
            try capture.start(Self.appender(request))
        } catch {
            task?.cancel()
            throw .unavailable("The microphone couldn't start.")
        }
    }

    /// Built outside the main actor: the recognizer calls back on its own queue.
    nonisolated private static func handler(
        _ deliver: @escaping @MainActor (String?, Bool) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let final = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in deliver(text, final) }
        }
    }

    nonisolated private static func appender(_ request: SFSpeechAudioBufferRecognitionRequest) -> @Sendable (AVAudioPCMBuffer) -> Void {
        nonisolated(unsafe) let request = request
        return { buffer in request.append(buffer) }
    }

    private func markDone() { isDone = true }

    func stopAndFinish() async -> String {
        capture.stop()
        request?.endAudio()
        // Wait briefly for the final result; keep the latest partial otherwise.
        var waited = 0
        while !isDone, waited < 15 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        task?.cancel()
        task = nil
        request = nil
        return latest
    }

    func cancel() {
        capture.stop()
        task?.cancel()
        task = nil
        request = nil
    }
}

// MARK: - SpeechAnalyzer (iOS 26)

@MainActor
private final class AnalyzerEngine: ListenEngine {
    private let capture = MicrophoneCapture()
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""

    /// The installed SpeechTranscriber locale equivalent to `locale`, if any.
    static func installedLocale(for locale: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let installed = await SpeechTranscriber.installedLocales
        let id = supported.identifier(.bcp47)
        return installed.contains { $0.identifier(.bcp47) == id } ? supported : nil
    }

    /// Asks the system to fetch the on-device model so the next session can use it.
    static func requestModelDownload(for locale: Locale) {
        Task.detached(priority: .background) {
            guard SpeechTranscriber.isAvailable,
                  let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return }
            let module = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
            if let request = try? await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try? await request.downloadAndInstall()
            }
        }
    }

    func start(locale: Locale, onPartial: @escaping @MainActor (String) -> Void) async throws {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber], considering: capture.inputFormat) else {
            throw ListenError.unavailable("No speech format")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = continuation

        resultsTask = Task { @MainActor [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters)
                    if result.isFinal {
                        self.finalized += text
                        self.volatile = ""
                    } else {
                        self.volatile = text
                    }
                    onPartial(self.transcript)
                }
            } catch {
                log.error("transcriber results ended: \(String(describing: error), privacy: .private)")
            }
        }

        try await analyzer.start(inputSequence: stream)
        try capture.start(Self.converter(to: format, from: capture.inputFormat, continuation: continuation))
    }

    private var transcript: String {
        (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func converter(
        to format: AVAudioFormat, from input: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        let converter = AVAudioConverter(from: input, to: format)
        converter?.primeMethod = .none
        return { buffer in
            guard let converter else { return }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var supplied = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: out))
            }
        }
    }

    func stopAndFinish() async -> String {
        capture.stop()
        continuation?.finish()
        continuation = nil
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzer = nil
        _ = await resultsTask?.value
        resultsTask = nil
        return transcript
    }

    func cancel() {
        capture.stop()
        continuation?.finish()
        continuation = nil
        resultsTask?.cancel()
        resultsTask = nil
        if let analyzer {
            self.analyzer = nil
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
