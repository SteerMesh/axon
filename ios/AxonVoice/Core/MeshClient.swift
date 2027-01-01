import Foundation
import os

/// Sends one turn to the Mesh agent endpoint.
protocol MeshTurnSending: Sendable {
    func send(messages: [ChatMessage], baseURL: String, token: String) async throws(MeshClient.Failure) -> MeshClient.Response
}

/// Calls `POST {base}/v1/agents/pa_voice_agent/turn` with `{ messages }` and reads
/// `{ reply, model, usage }` (the bb-site `functions/agents/backend.js` shape).
struct MeshClient: MeshTurnSending {
    static let agent = "pa_voice_agent"
    /// No default host: the owner enters their own tailnet address in Settings.
    static let defaultBaseURL = ""
    static let baseURLPlaceholder = "https://<your-host>.<tailnet>.ts.net:8444"

    enum Failure: Error, Equatable {
        case notConfigured
        case invalidBaseURL
        case tls                // certificate not trusted or TLS handshake failed
        case offline            // no network path, host unreachable, DNS failure (Tailscale down)
        case timeout
        case unauthorized       // 401 / 403: token missing, wrong or revoked
        case http(Int)
        case badResponse
        case cancelled
    }

    struct Response: Equatable, Sendable {
        var reply: String
        var model: String?
    }

    private struct RequestBody: Encodable { var messages: [ChatMessage] }

    var session: URLSession
    var timeout: TimeInterval = 60

    /// Mirrors bb-site's `validateBackendUrl`: an https origin with an optional base path,
    /// no credentials, query or fragment. The bearer token only ever travels over TLS.
    static func endpoint(base raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        var base = components
        var path = base.path
        while path.hasSuffix("/") { path.removeLast() }
        base.path = path + "/v1/agents/\(agent)/turn"
        return base.url
    }

    func send(messages: [ChatMessage], baseURL: String, token: String) async throws(Failure) -> Response {
        guard !token.isEmpty,
              !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .notConfigured }
        guard let url = Self.endpoint(base: baseURL) else { throw .invalidBaseURL }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            request.httpBody = try JSONEncoder().encode(RequestBody(messages: messages))
        } catch {
            throw .badResponse
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
        } catch {
            throw Self.classify(error)
        }
        guard let http = response as? HTTPURLResponse else { throw .badResponse }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw .unauthorized
        default: throw .http(http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reply = object["reply"] as? String, !(object["reply"] is NSNumber) else {
            throw .badResponse
        }
        return Response(reply: reply, model: object["model"] as? String)
    }

    static func classify(_ error: any Error) -> Failure {
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .offline }
        switch urlError.code {
        case .cancelled: return .cancelled
        case .timedOut: return .timeout
        case .userAuthenticationRequired: return .unauthorized
        case .httpTooManyRedirects, .redirectToNonExistentLocation: return .badResponse
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return .tls
        default: return .offline
        }
    }
}

/// Never forwards the bearer token to another location: redirects are refused.
final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

extension MeshClient.Failure {
    /// Short spoken sentence for the failure.
    var spoken: String {
        switch self {
        case .notConfigured: "I'm not set up yet. Add your Mesh address and token in Settings."
        case .tls: "I can't make a secure connection to Mesh. Check the address in Settings."
        case .invalidBaseURL: "The Mesh address in Settings isn't a valid https address."
        case .offline: "I can't reach Mesh. Check that Tailscale is connected."
        case .timeout: "Mesh is taking too long to answer. Try again."
        case .unauthorized: "Mesh rejected my token. Check it in Settings."
        case .http(let code): "Mesh had a problem, error \(code). Try again."
        case .badResponse: PAReply.fallbackSentence
        case .cancelled: "Cancelled."
        }
    }

    var isOffline: Bool { self == .offline }
}
