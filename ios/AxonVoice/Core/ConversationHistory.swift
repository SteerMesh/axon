import Foundation

/// One message in the mesh endpoint's request body (`{ role, content }`).
struct ChatMessage: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }
    var role: Role
    var content: String
}

/// The conversation the app keeps for context. It is never shown as a chat; at most
/// the last `maxTurns` messages are sent (contract section 1).
///
/// A "turn" is one message. The window always starts with a user message and ends with
/// the new user message, matching the endpoint's history rules (alternating roles, the
/// visitor speaks last).
struct ConversationHistory: Equatable, Sendable {
    static let maxTurns = 8

    private(set) var messages: [ChatMessage] = []

    /// Records a completed exchange. Older user turns are stored as their REQUEST block
    /// only: stale context blocks are never resent.
    mutating func record(request: String, reply: String) {
        messages.append(ChatMessage(role: .user, content: ContextBuilder.requestBlock(request)))
        messages.append(ChatMessage(role: .assistant, content: reply))
        // Keep memory bounded; only the tail is ever sent.
        if messages.count > Self.maxTurns * 4 {
            messages.removeFirst(messages.count - Self.maxTurns * 4)
        }
    }

    mutating func clear() { messages.removeAll() }

    /// The request body messages: the trimmed history plus the new user message.
    func outgoing(newUserMessage: String) -> [ChatMessage] {
        Self.trim(messages + [ChatMessage(role: .user, content: newUserMessage)], maxTurns: Self.maxTurns)
    }

    /// Keeps at most `maxTurns` trailing messages, then drops leading assistant
    /// messages so the window starts with the user.
    static func trim(_ messages: [ChatMessage], maxTurns: Int) -> [ChatMessage] {
        guard maxTurns > 0 else { return [] }
        var window = Array(messages.suffix(maxTurns))
        while let first = window.first, first.role != .user { window.removeFirst() }
        return window
    }
}
