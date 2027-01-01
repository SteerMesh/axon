import Foundation
import Testing
@testable import AxonVoice

final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Result<(Int, Data), URLError>)?
    /// When set, the stub answers with a 302 to this URL.
    nonisolated(unsafe) static var redirectTo: URL?
    nonisolated(unsafe) static var requestCount = 0
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requestCount += 1
        if let target = Self.redirectTo {
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": target.absoluteString])!
            var next = URLRequest(url: target)
            next.allHTTPHeaderFields = request.allHTTPHeaderFields
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Self.lastRequest = request
        Self.lastBody = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open(); defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            return data
        }
        switch Self.handler?(request) ?? .failure(URLError(.unknown)) {
        case .success(let (status, body)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@Suite("Mesh client", .serialized)
struct MeshClientTests {
    let client: MeshClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return MeshClient(session: URLSession(configuration: configuration))
    }()

    @Test(arguments: [
        ("https://mesh-host.example-tailnet.ts.net:8444", "https://mesh-host.example-tailnet.ts.net:8444/v1/agents/pa_voice_agent/turn"),
        ("https://mesh-host.example-tailnet.ts.net:8444/", "https://mesh-host.example-tailnet.ts.net:8444/v1/agents/pa_voice_agent/turn"),
        ("  https://host/base//  ", "https://host/base/v1/agents/pa_voice_agent/turn"),
    ])
    func endpoint(base: String, expected: String) {
        #expect(MeshClient.endpoint(base: base)?.absoluteString == expected)
    }

    @Test(arguments: ["http://host", "https://u:p@host", "https://host?x=1", "https://host#f", "host", "", "ftp://host"])
    func rejectedBase(base: String) { #expect(MeshClient.endpoint(base: base) == nil) }

    @Test func sendsTheMeshShapeAndReadsReply() async throws {
        StubProtocol.handler = { _ in
            .success((200, Data(#"{"reply": "```pa-reply\n{\"say\": \"Hi.\"}\n```", "model": "m", "usage": {"input_tokens": 3}}"#.utf8)))
        }
        let response = try await client.send(messages: [ChatMessage(role: .user, content: "hello")],
                                             baseURL: "https://host:8444", token: "secret-token")
        #expect(response.reply.contains("pa-reply"))
        #expect(response.model == "m")

        let request = try #require(StubProtocol.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://host:8444/v1/agents/pa_voice_agent/turn")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(StubProtocol.lastBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(object.keys) == ["messages"])
        #expect(object["messages"] as? [[String: String]] == [["role": "user", "content": "hello"]])
    }

    @Test func classifiesFailures() async {
        func failure(_ handler: @escaping @Sendable (URLRequest) -> Result<(Int, Data), URLError>) async -> MeshClient.Failure? {
            StubProtocol.handler = handler
            do {
                _ = try await client.send(messages: [ChatMessage(role: .user, content: "x")], baseURL: "https://h", token: "t")
                return nil
            } catch { return error }
        }
        #expect(await failure { _ in .success((401, Data())) } == .unauthorized)
        #expect(await failure { _ in .success((403, Data())) } == .unauthorized)
        #expect(await failure { _ in .success((502, Data())) } == .http(502))
        #expect(await failure { _ in .success((200, Data("not json".utf8))) } == .badResponse)
        #expect(await failure { _ in .success((200, Data(#"{"reply": 5}"#.utf8))) } == .badResponse)
        #expect(await failure { _ in .failure(URLError(.cannotConnectToHost)) } == .offline)
        #expect(await failure { _ in .failure(URLError(.cannotFindHost)) } == .offline)
        #expect(await failure { _ in .failure(URLError(.notConnectedToInternet)) } == .offline)
        #expect(await failure { _ in .failure(URLError(.timedOut)) } == .timeout)
    }

    @Test func redirectsAreRefusedAndTheTokenStaysPut() async {
        StubProtocol.redirectTo = URL(string: "https://elsewhere.example/steal")
        StubProtocol.requestCount = 0
        defer { StubProtocol.redirectTo = nil }
        await #expect(throws: MeshClient.Failure.http(302)) {
            try await client.send(messages: [ChatMessage(role: .user, content: "x")], baseURL: "https://h", token: "t")
        }
        #expect(StubProtocol.requestCount == 1)
    }

    @Test func tlsFailuresHaveTheirOwnCase() {
        #expect(MeshClient.classify(URLError(.serverCertificateUntrusted)) == .tls)
        #expect(MeshClient.classify(URLError(.secureConnectionFailed)) == .tls)
        #expect(MeshClient.classify(URLError(.cannotConnectToHost)) == .offline)
    }

    @Test func refusesWithoutTokenOrHttps() async {
        await #expect(throws: MeshClient.Failure.notConfigured) {
            try await client.send(messages: [], baseURL: "https://h", token: "")
        }
        await #expect(throws: MeshClient.Failure.notConfigured) {
            try await client.send(messages: [], baseURL: "  ", token: "t")
        }
        await #expect(throws: MeshClient.Failure.invalidBaseURL) {
            try await client.send(messages: [], baseURL: "http://h", token: "t")
        }
    }
}

@Suite("Action helpers")
struct ActionHelperTests {
    @Test func phoneAndEmailDetection() {
        #expect(ActionPerformer.looksLikePhone("+1 (555) 010-0100"))
        #expect(!ActionPerformer.looksLikePhone("Ana"))
        #expect(!ActionPerformer.looksLikePhone("12"))
        #expect(ActionPerformer.looksLikeEmail("ana@example.com"))
        #expect(!ActionPerformer.looksLikeEmail("Ana López"))
        #expect(ActionPerformer.dialable("+1 (555) 010-0100") == "+15550100100")
        #expect(ActionPerformer.dialable("555 0100;ext=1") == "55501001")
    }

    @Test func githubTokenRules() {
        #expect(AppSettings.githubTokenProblem("ghp_abcdef") != nil)
        #expect(AppSettings.githubTokenProblem("gho_abcdef") != nil)
        #expect(AppSettings.githubTokenProblem("random") != nil)
        #expect(AppSettings.githubTokenProblem("github_pat_11AAAA") == nil)
        #expect(AppSettings.githubTokenProblem("") == nil)
        #expect(GitHubProvider.hasBroadScopes("repo, read:org"))
        #expect(GitHubProvider.hasBroadScopes("read:org, repo"))
        #expect(!GitHubProvider.hasBroadScopes("public_repo"))
        #expect(!GitHubProvider.hasBroadScopes(""))
        #expect(!GitHubProvider.hasBroadScopes(nil))
    }

    @Test func cardDetailsSayExactlyWhatHappens() {
        let zone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US")
        #expect(ActionDescription.detail(for: .openPR(repo: "SteerMesh/mesh", number: 201), timeZone: zone, locale: locale)
                == "Open SteerMesh/mesh #201 on GitHub")
        #expect(ActionDescription.detail(for: .composeMessage(to: "Ana", body: "Late"), timeZone: zone, locale: locale)
                == "Draft a message to Ana: \u{201C}Late\u{201D}. You send it.")
        #expect(ActionDescription.detail(for: .reply(text: "And tomorrow?")) == "Ask: \u{201C}And tomorrow?\u{201D}")
        let url = URL(string: "https://docs.steermesh.dev/a/very/long/path?x=1")!
        #expect(ActionDescription.detail(for: .openURL(url)) == "Open https://docs.steermesh.dev/a/very/long/path?x=1 in Safari")
        let start = ISO8601Offset.parse("2027-01-02T23:00:00-05:00")!
        let end = ISO8601Offset.parse("2027-01-03T01:00:00-05:00")!
        let event = ActionDescription.detail(for: .createEvent(title: "Party", start: start, end: end, location: nil, notes: nil),
                                             timeZone: zone, locale: locale)
        #expect(event.contains("Jan 2, 2027") && event.contains("Jan 3, 2027"))
        let due = ActionDescription.detail(for: .createReminder(title: "Pay", due: start, notes: nil), timeZone: zone, locale: locale)
        #expect(due.hasSuffix("with an alert then"))
        #expect(ActionCard.detailLineLimit(.openURL(url)) == nil)
    }
}
