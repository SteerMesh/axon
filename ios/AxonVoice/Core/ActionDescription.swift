import Foundation

/// What an action card says it will do (contract section 4: "the card shows exactly what
/// will happen") and which SF Symbol it uses.
enum ActionDescription {
    static func symbol(for kind: PAAction.Kind) -> String {
        switch kind {
        case .reply: "bubble.left.and.text.bubble.right"
        case .createReminder: "checklist"
        case .createEvent: "calendar.badge.plus"
        case .composeMessage: "message"
        case .call: "phone"
        case .openURL: "safari"
        case .openPR: "arrow.triangle.pull"
        case .copy: "doc.on.doc"
        }
    }

    static func detail(for kind: PAAction.Kind, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        switch kind {
        case .reply(let text):
            return "Ask: \u{201C}\(text)\u{201D}"
        case .createReminder(let title, let due, _):
            if let due { return "Add reminder \u{201C}\(title)\u{201D}, due \(format(due, timeZone, locale))" }
            return "Add reminder \u{201C}\(title)\u{201D}"
        case .createEvent(let title, let start, let end, let location, _):
            var text = "Add event \u{201C}\(title)\u{201D}, \(format(start, timeZone, locale)) to \(time(end, timeZone, locale))"
            if let location, !location.isEmpty { text += " at \(location)" }
            return text
        case .composeMessage(let to, let body):
            return "Draft a message to \(to): \u{201C}\(body)\u{201D}. You send it."
        case .call(let to):
            return "Call \(to). iPhone asks before dialling."
        case .openURL(let url):
            return "Open \(url.host() ?? url.absoluteString) in Safari"
        case .openPR(let repo, let number):
            return "Open \(repo) #\(number) on GitHub"
        case .copy(let text):
            return "Copy \u{201C}\(text)\u{201D}"
        }
    }

    private static func format(_ date: Date, _ zone: TimeZone, _ locale: Locale) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
        style.timeZone = zone
        return date.formatted(style)
    }

    private static func time(_ date: Date, _ zone: TimeZone, _ locale: Locale) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
        style.timeZone = zone
        return date.formatted(style)
    }
}
