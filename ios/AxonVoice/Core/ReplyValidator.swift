import Foundation

/// Strict validator for the agent's `pa-reply` (contract v1, sections 3 and 4).
///
/// The app may tighten the contract but never loosen it. Tightenings applied here:
/// required strings (`reply.text`, titles, `to`, `body`, `copy.text`) must be
/// non-empty after trimming; `open_pr.number` must be a positive integer; `open_url`
/// must not carry credentials or a non-443 port and is at most 2048 units; a
/// `*.steermesh.dev` host is exactly one label under `steermesh.dev`.
enum ReplyValidator {
    enum Failure: Error, Equatable {
        case notAFencedBlock
        case invalidJSON
        case unknownKey(String)
        case missingKey(String)
        case wrongType(String)
        case tooLong(String)
        case empty(String)
        case tooManyActions
        case duplicateID(String)
        case invalidID(String)
        case unknownKind(String)
        case invalidDate(String)
        case endNotAfterStart
        case urlNotAllowed(String)
        case invalidRepo(String)
    }

    static let maxSay = 400
    static let maxShow = 600
    static let maxActions = 4
    static let maxLabel = 40

    /// Validates the raw reply text. Returns the fallback reply on any failure.
    static func parseOrFallback(_ raw: String) -> PAReply {
        (try? validate(raw)) ?? .fallback
    }

    static func validate(_ raw: String) throws(Failure) -> PAReply {
        let json = try extractFence(raw)
        guard !JSONDuplicateKeys.violation(json) else { throw .invalidJSON }
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = object as? [String: Any] else { throw .invalidJSON }
        return try validate(root: root)
    }

    // MARK: Fence

    /// The reply must be exactly one fenced block with the info string `pa-reply`
    /// and nothing outside it (surrounding whitespace is tolerated).
    static func extractFence(_ raw: String) throws(Failure) -> String {
        // U+FEFF is not trimmed: a leading BOM makes the reply invalid.
        var trimSet = CharacterSet.whitespacesAndNewlines
        trimSet.remove(Unicode.Scalar(0xFEFF)!)
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: trimSet)
        guard !text.hasPrefix("\u{FEFF}") else { throw .notAFencedBlock }
        let opener = "```pa-reply\n"
        guard text.hasPrefix(opener), text.hasSuffix("\n```") else { throw .notAFencedBlock }
        let body = text.dropFirst(opener.count).dropLast(4)
        // A second fence inside means more than one block, or text between blocks.
        guard !body.contains("```") else { throw .notAFencedBlock }
        return String(body)
    }

    // MARK: Root

    static func validate(root: [String: Any]) throws(Failure) -> PAReply {
        try exactKeys(root, required: ["say"], optional: ["show", "actions"], path: "reply")

        let say = try string(root["say"], path: "say", max: maxSay, nonEmpty: true)
        var show: String?
        if root.keys.contains("show") {
            show = try string(root["show"], path: "show", max: maxShow, nonEmpty: false)
        }

        var actions: [PAAction] = []
        if root.keys.contains("actions") {
            guard let list = root["actions"] as? [Any] else { throw .wrongType("actions") }
            guard list.count <= maxActions else { throw .tooManyActions }
            var seen = Set<String>()
            for (index, item) in list.enumerated() {
                let action = try validate(action: item, path: "actions[\(index)]")
                guard seen.insert(action.id).inserted else { throw .duplicateID(action.id) }
                actions.append(action)
            }
        }
        return PAReply(say: say, show: show, actions: actions)
    }

    // MARK: Actions

    nonisolated(unsafe) private static let idPattern = try! Regex(#"^[a-z0-9_-]{1,32}$"#)
    nonisolated(unsafe) private static let repoPattern = try! Regex(#"^(SteerMesh|BrainBreaking)/[A-Za-z0-9._-]{1,100}$"#)

    static func validate(action item: Any, path: String) throws(Failure) -> PAAction {
        guard let object = item as? [String: Any] else { throw .wrongType(path) }
        try exactKeys(object, required: ["id", "kind", "label", "params"], optional: [], path: path)

        guard let id = object["id"] as? String, isString(object["id"]) else { throw .wrongType("\(path).id") }
        guard (try? idPattern.wholeMatch(in: id)) != nil else { throw .invalidID(id) }
        guard let kind = object["kind"] as? String, isString(object["kind"]) else {
            throw .wrongType("\(path).kind")
        }
        let label = try string(object["label"], path: "\(path).label", max: maxLabel, nonEmpty: true)
        guard let params = object["params"] as? [String: Any] else { throw .wrongType("\(path).params") }
        let p = "\(path).params"

        let parsed: PAAction.Kind
        switch kind {
        case "reply":
            try exactKeys(params, required: ["text"], optional: [], path: p)
            parsed = .reply(text: try string(params["text"], path: "\(p).text", max: 200, nonEmpty: true))

        case "create_reminder":
            try exactKeys(params, required: ["title"], optional: ["due", "notes"], path: p)
            let title = try string(params["title"], path: "\(p).title", max: 120, nonEmpty: true)
            var due: Date?
            if params.keys.contains("due") { due = try date(params["due"], path: "\(p).due") }
            var notes: String?
            if params.keys.contains("notes") {
                notes = try string(params["notes"], path: "\(p).notes", max: 500, nonEmpty: false)
            }
            parsed = .createReminder(title: title, due: due, notes: notes)

        case "create_event":
            try exactKeys(params, required: ["title", "start", "end"], optional: ["location", "notes"], path: p)
            let title = try string(params["title"], path: "\(p).title", max: 120, nonEmpty: true)
            let start = try date(params["start"], path: "\(p).start")
            let end = try date(params["end"], path: "\(p).end")
            guard end > start else { throw .endNotAfterStart }
            guard end.timeIntervalSince(start) <= 31 * 86_400 else { throw .invalidDate("\(p).end") }
            var location: String?
            if params.keys.contains("location") {
                location = try string(params["location"], path: "\(p).location", max: 120, nonEmpty: false)
            }
            var notes: String?
            if params.keys.contains("notes") {
                notes = try string(params["notes"], path: "\(p).notes", max: 500, nonEmpty: false)
            }
            parsed = .createEvent(title: title, start: start, end: end, location: location, notes: notes)

        case "compose_message":
            try exactKeys(params, required: ["to", "body"], optional: [], path: p)
            parsed = .composeMessage(
                to: try string(params["to"], path: "\(p).to", max: 80, nonEmpty: true),
                body: try string(params["body"], path: "\(p).body", max: 500, nonEmpty: true))

        case "call":
            try exactKeys(params, required: ["to"], optional: [], path: p)
            parsed = .call(to: try string(params["to"], path: "\(p).to", max: 80, nonEmpty: true))

        case "open_url":
            try exactKeys(params, required: ["url"], optional: [], path: p)
            let raw = try string(params["url"], path: "\(p).url", max: 2048, nonEmpty: true)
            guard let url = allowedURL(raw) else { throw .urlNotAllowed(raw) }
            parsed = .openURL(url)

        case "open_pr":
            try exactKeys(params, required: ["repo", "number"], optional: [], path: p)
            let repo = try string(params["repo"], path: "\(p).repo", max: 140, nonEmpty: true)
            guard (try? repoPattern.wholeMatch(in: repo)) != nil,
                  !repo.hasSuffix("/."), !repo.hasSuffix("/..") else { throw .invalidRepo(repo) }
            guard let number = integer(params["number"]), number >= 1 else {
                throw .wrongType("\(p).number")
            }
            parsed = .openPR(repo: repo, number: number)

        case "copy":
            try exactKeys(params, required: ["text"], optional: [], path: p)
            parsed = .copy(text: try string(params["text"], path: "\(p).text", max: 500, nonEmpty: true))

        default:
            throw .unknownKind(kind)
        }
        return PAAction(id: id, label: label, kind: parsed)
    }

    // MARK: URL allowlist

    /// https only; host `github.com`, `www.brainbreaking.com` or `<label>.steermesh.dev`.
    /// The host must be plain lowercase-able ASCII (no percent-encoding, IDN, trailing dot,
    /// leading hyphen or labels over 63 characters); the returned URL is rebuilt from the
    /// lowercased host so what opens is exactly what was checked.
    static func allowedURL(_ raw: String) -> URL? {
        guard raw.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0 != "\\" }),
              var components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443,
              let encodedHost = components.percentEncodedHost, !encodedHost.isEmpty else { return nil }
        let host = encodedHost.lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !host.hasSuffix("."), !host.hasPrefix("xn--"), !host.contains(".xn--"),
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
              }) else { return nil }

        let allowed: Bool
        if host == "github.com" || host == "www.brainbreaking.com" {
            allowed = true
        } else {
            allowed = labels.count == 3 && labels[1] == "steermesh" && labels[2] == "dev"
        }
        guard allowed else { return nil }
        components.scheme = "https"
        components.percentEncodedHost = host
        components.port = nil
        return components.url
    }

    // MARK: Primitives

    private static func exactKeys(_ object: [String: Any], required: Set<String>, optional: Set<String>,
                                  path: String) throws(Failure) {
        for key in object.keys where !required.contains(key) && !optional.contains(key) {
            throw .unknownKey("\(path).\(key)")
        }
        for key in required.sorted() where !object.keys.contains(key) {
            throw .missingKey("\(path).\(key)")
        }
    }

    /// True for JSON strings only (JSONSerialization bridges numbers and booleans separately).
    private static func isString(_ value: Any?) -> Bool {
        guard let value else { return false }
        return value is String && !(value is NSNumber)
    }

    private static func string(_ value: Any?, path: String, max: Int, nonEmpty: Bool) throws(Failure) -> String {
        guard isString(value), let text = value as? String else { throw .wrongType(path) }
        guard text.utf16.count <= max else { throw .tooLong(path) }
        if nonEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw .empty(path) }
        return text
    }

    private static func date(_ value: Any?, path: String) throws(Failure) -> Date {
        guard isString(value), let text = value as? String else { throw .wrongType(path) }
        guard let date = ISO8601Offset.parse(text) else { throw .invalidDate(path) }
        return date
    }

    /// A JSON integer: not a boolean, not a fraction, not a string.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !(value is String) else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        // Numbers written with a fraction or exponent (1.0, 1e2) come back as doubles: reject.
        let type = String(cString: number.objCType)
        if type == "d" || type == "f" { return nil }
        guard let int = Int(exactly: number.int64Value), number.int64Value <= Int64(Int32.max) else { return nil }
        return int
    }
}
