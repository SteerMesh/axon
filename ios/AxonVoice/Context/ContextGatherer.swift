import Foundation

/// Collects the context blocks a request needs (contract section 2): a block is attached
/// only when the request probably needs it, the source is enabled in Settings and the
/// permission is granted.
@MainActor
final class ContextGatherer {
    private let eventKit: EventKitProvider?
    private let github: GitHubProvider?
    private let settings: AppSettings

    init(settings: AppSettings, eventKit: EventKitProvider?, github: GitHubProvider?) {
        self.settings = settings
        self.eventKit = eventKit
        self.github = github
    }

    /// True once GitHub reported that the token has the broad `repo` scope.
    private(set) var githubTokenTooBroad = false

    func invalidateGitHub() {
        guard let github else { return }
        githubTokenTooBroad = false
        Task { await github.invalidate() }
    }

    func snapshot(for request: String, now: Date = Date()) async -> ContextSnapshot {
        let needs = ContextNeeds.detect(in: request)
        var snapshot = ContextSnapshot(now: now, timeZone: .current,
                                       locale: settings.speechLocale.identifier(.bcp47))
        let wantsCalendar = needs.contains(.calendar) && settings.useCalendar
        let wantsReminders = needs.contains(.reminders) && settings.useReminders
        let wantsGitHub = needs.contains(.github) && settings.useGitHub

        let github = wantsGitHub ? self.github : nil
        async let repos: [RepoStatus]? = github?.status(now: now)
        if wantsCalendar { snapshot.calendar = await eventKit?.events(now: now) }
        if wantsReminders { snapshot.reminders = await eventKit?.openReminders() }
        snapshot.github = await repos
        if let github, await github.tokenHasBroadScopes { githubTokenTooBroad = true }
        return snapshot
    }
}
