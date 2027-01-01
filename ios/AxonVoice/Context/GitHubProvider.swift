import Foundation
import os

/// Read-only GitHub status for `SteerMesh/*` and `BrainBreaking/bb-site`: open PRs, the
/// last merged PR and the default branch's check status. Results are cached 5 minutes.
/// The optional fine-grained token is read per call from the Keychain and never logged.
actor GitHubProvider {
    static let cacheLifetime: TimeInterval = 5 * 60
    static let maxSteerMeshRepos = 8

    private let session: URLSession
    private let tokenSource: @Sendable () -> String?
    private var cache: (at: Date, repos: [RepoStatus])?
    /// Set when GitHub's `X-OAuth-Scopes` header lists `repo` (a classic, writable token).
    private(set) var tokenHasBroadScopes = false

    init(session: URLSession, tokenSource: @escaping @Sendable () -> String?) {
        self.session = session
        self.tokenSource = tokenSource
    }

    func invalidate() {
        cache = nil
        tokenHasBroadScopes = false
    }

    static func hasBroadScopes(_ header: String?) -> Bool {
        guard let header else { return false }
        return header.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "repo" }
    }

    /// Repo statuses, or nil when GitHub can't be reached at all.
    func status(now: Date = Date()) async -> [RepoStatus]? {
        if let cache, now.timeIntervalSince(cache.at) < Self.cacheLifetime { return cache.repos }
        let token = tokenSource()

        var targets: [(owner: String, name: String, branch: String)] = []
        if let repos: [Repo] = await get("/orgs/SteerMesh/repos?per_page=100&sort=pushed&type=all", token: token) {
            targets += repos.filter { !$0.archived }
                .sorted { ($0.pushed_at ?? "") > ($1.pushed_at ?? "") }
                .prefix(Self.maxSteerMeshRepos)
                .map { ("SteerMesh", $0.name, $0.default_branch) }
        }
        if let site: Repo = await get("/repos/BrainBreaking/bb-site", token: token) {
            targets.append(("BrainBreaking", site.name, site.default_branch))
        }
        guard !targets.isEmpty else { return nil }

        let results = await withTaskGroup(of: (Int, RepoStatus?).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask { (index, await self.repoStatus(owner: target.owner, name: target.name,
                                                              branch: target.branch, token: token)) }
            }
            var out: [(Int, RepoStatus)] = []
            for await (index, status) in group { if let status { out.append((index, status)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        cache = (now, results)
        return results
    }

    private func repoStatus(owner: String, name: String, branch: String, token: String?) async -> RepoStatus? {
        let base = "/repos/\(owner)/\(name)"
        async let openPRs: [Pull]? = get("\(base)/pulls?state=open&per_page=20&sort=created&direction=desc", token: token)
        async let closed: [Pull]? = get("\(base)/pulls?state=closed&per_page=20&sort=updated&direction=desc", token: token)
        async let checks: CheckRuns? = get("\(base)/commits/\(branch)/check-runs?per_page=50", token: token)
        guard let open = await openPRs else { return nil }
        let merged = (await closed ?? []).filter { $0.merged_at != nil }
            .max { ($0.merged_at ?? "") < ($1.merged_at ?? "") }
        return RepoStatus(
            name: name,
            openPRs: open.prefix(3).map { .init(number: $0.number, title: $0.title) },
            openPRCount: open.count,
            lastMergeSHA: merged?.merge_commit_sha,
            lastMergeAt: merged?.merged_at.flatMap(ISO8601Offset.parse),
            ci: Self.ciState(await checks))
    }

    static func ciState(_ checks: CheckRuns?) -> RepoStatus.CIState {
        guard let checks else { return .unknown }
        if checks.check_runs.isEmpty { return .none }
        if checks.check_runs.contains(where: { $0.status != "completed" }) { return .running }
        let bad: Set<String> = ["failure", "timed_out", "cancelled", "action_required", "startup_failure"]
        return checks.check_runs.contains { bad.contains($0.conclusion ?? "") } ? .red : .green
    }

    private func get<T: Decodable & Sendable>(_ path: String, token: String?) async -> T? {
        guard let url = URL(string: "https://api.github.com" + path) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("AxonVoice", forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await session.data(for: request, delegate: NoRedirects.shared),
              let http = response as? HTTPURLResponse else { return nil }
        if Self.hasBroadScopes(http.value(forHTTPHeaderField: "X-OAuth-Scopes")) { tokenHasBroadScopes = true }
        guard http.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: API shapes (only the fields used)

    struct Repo: Decodable, Sendable {
        var name: String
        var default_branch: String
        var archived: Bool
        var pushed_at: String?
    }

    struct Pull: Decodable, Sendable {
        var number: Int
        var title: String
        var merged_at: String?
        var merge_commit_sha: String?
    }

    struct CheckRuns: Decodable, Sendable {
        struct Run: Decodable, Sendable { var status: String; var conclusion: String? }
        var check_runs: [Run]
    }
}
