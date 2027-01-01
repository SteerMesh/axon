import AVFoundation

/// What the voice loop needs from the audio session; tests substitute a recorder.
@MainActor
protocol AudioSessionControlling: AnyObject {
    /// Ends the app's audio so ducked music comes back.
    func deactivate()
}

@MainActor
final class SystemAudioSession: AudioSessionControlling {
    func deactivate() { AudioSessionController.deactivate() }
}

/// The app's audio session: record-and-play while listening, spoken-audio playback while
/// speaking, deactivated (letting other audio resume) when idle. All changes go through
/// one serial queue so a late deactivation can never undo a newer activation.
enum AudioSessionController {
    private static let queue = DispatchQueue(label: "com.brainbreaking.axon.voice.audio-session")

    static func activateForListening() throws {
        try queue.sync {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
            try session.setActive(true, options: [])
        }
    }

    static func activateForSpeaking() throws {
        try queue.sync {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: [])
        }
    }

    /// Asynchronous: deactivation can block while other audio resumes.
    static func deactivate() {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }
}
