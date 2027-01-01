import Foundation

/// A validated `pa-reply` (contract v1, sections 3 and 4).
struct PAReply: Equatable, Sendable {
    var say: String
    var show: String?
    var actions: [PAAction]

    /// What the app speaks and shows when a reply is invalid (contract section 3).
    static let fallbackSentence = "Sorry, I didn't get that. Try again."
    static let fallback = PAReply(say: fallbackSentence, show: nil, actions: [])
}

struct PAAction: Equatable, Sendable, Identifiable {
    var id: String
    var label: String
    var kind: Kind

    enum Kind: Equatable, Sendable {
        case reply(text: String)
        case createReminder(title: String, due: Date?, notes: String?)
        case createEvent(title: String, start: Date, end: Date, location: String?, notes: String?)
        case composeMessage(to: String, body: String)
        case call(to: String)
        case openURL(URL)
        case openPR(repo: String, number: Int)
        case copy(text: String)

        var name: String {
            switch self {
            case .reply: "reply"
            case .createReminder: "create_reminder"
            case .createEvent: "create_event"
            case .composeMessage: "compose_message"
            case .call: "call"
            case .openURL: "open_url"
            case .openPR: "open_pr"
            case .copy: "copy"
            }
        }
    }
}

extension PAAction.Kind {
    /// The GitHub pull request URL for an `open_pr` action.
    static func pullRequestURL(repo: String, number: Int) -> URL? {
        URL(string: "https://github.com/\(repo)/pull/\(number)")
    }
}
