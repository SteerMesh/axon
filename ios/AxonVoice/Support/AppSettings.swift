import Foundation
import Observation

/// Non-secret settings (UserDefaults) plus access to the two Keychain tokens.
@MainActor
@Observable
final class AppSettings {
    enum SpeechLanguage: String, CaseIterable, Identifiable, Sendable {
        case device, english = "en-US", spanish = "es-ES"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .device: "Device language"
            case .english: "English (US)"
            case .spanish: "Español (España)"
            }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let secrets: any SecretStore

    var baseURL: String { didSet { defaults.set(baseURL, forKey: "baseURL") } }
    var language: SpeechLanguage { didSet { defaults.set(language.rawValue, forKey: "language") } }
    var useCalendar: Bool { didSet { defaults.set(useCalendar, forKey: "useCalendar") } }
    var useReminders: Bool { didSet { defaults.set(useReminders, forKey: "useReminders") } }
    var useGitHub: Bool { didSet { defaults.set(useGitHub, forKey: "useGitHub") } }
    var speakReplies: Bool { didSet { defaults.set(speakReplies, forKey: "speakReplies") } }

    /// Whether a token is stored (the value itself is never kept in memory here).
    private(set) var hasMeshToken: Bool
    private(set) var hasGitHubToken: Bool

    init(defaults: UserDefaults = .standard, secrets: any SecretStore) {
        self.defaults = defaults
        self.secrets = secrets
        baseURL = defaults.string(forKey: "baseURL") ?? MeshClient.defaultBaseURL
        language = SpeechLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .device
        useCalendar = defaults.object(forKey: "useCalendar") as? Bool ?? true
        useReminders = defaults.object(forKey: "useReminders") as? Bool ?? true
        useGitHub = defaults.object(forKey: "useGitHub") as? Bool ?? true
        speakReplies = defaults.object(forKey: "speakReplies") as? Bool ?? true
        hasMeshToken = secrets.read(.meshToken) != nil
        hasGitHubToken = secrets.read(.githubToken) != nil
    }

    func token(_ key: SecretKey) -> String? { secrets.read(key) }

    func setToken(_ key: SecretKey, _ value: String?) {
        secrets.write(key, value: value)
        hasMeshToken = secrets.read(.meshToken) != nil
        hasGitHubToken = secrets.read(.githubToken) != nil
    }

    /// The speech locale: the chosen one, or the device's if it is Spanish, else en-US.
    var speechLocale: Locale {
        switch language {
        case .english: return Locale(identifier: "en-US")
        case .spanish: return Locale(identifier: "es-ES")
        case .device:
            let preferred = Locale.preferredLanguages.first ?? "en-US"
            if preferred.hasPrefix("es") {
                return Locale(identifier: preferred.contains("-") ? preferred : "es-ES")
            }
            return Locale(identifier: preferred.hasPrefix("en") ? preferred : "en-US")
        }
    }
}
