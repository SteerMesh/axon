import Contacts
import Foundation
import MessageUI
import UIKit

struct Recipient: Identifiable, Equatable, Sendable {
    var id: String { value }
    var label: String   // "Ana López, mobile"
    var value: String   // a phone number or email address
}

/// The side effects behind action cards. Each one runs only after the user taps the card
/// (and, for EventKit writes, confirms the sheet).
@MainActor
final class ActionPerformer {
    let eventKit: EventKitProvider?
    private let contacts = CNContactStore()
    var openURL: (URL) -> Void = { UIApplication.shared.open($0) }

    init(eventKit: EventKitProvider?) {
        self.eventKit = eventKit
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
    }

    /// Opens in Safari (https only; the validator already enforced the allowlist).
    func open(_ url: URL) {
        guard url.scheme == "https" else { return }
        openURL(url)
    }

    var canSendText: Bool { MFMessageComposeViewController.canSendText() }

    func call(_ number: String) {
        let digits = Self.dialable(number)
        guard !digits.isEmpty, let url = URL(string: "tel:\(digits)") else { return }
        // iOS shows its own call prompt before dialling.
        openURL(url)
    }

    func addReminder(title: String, due: Date?, notes: String?) async throws {
        guard let eventKit else { throw EventKitError.noDefault }
        try await eventKit.addReminder(title: title, due: due, notes: notes)
    }

    func addEvent(title: String, start: Date, end: Date, location: String?, notes: String?) async throws {
        guard let eventKit else { throw EventKitError.noDefault }
        try await eventKit.addEvent(title: title, start: start, end: end, location: location, notes: notes)
    }

    // MARK: Recipients

    /// A phone number or email is used as is; a name is looked up in Contacts (the
    /// permission prompt appears the first time).
    func recipients(for to: String, forMessage: Bool) async -> [Recipient] {
        let trimmed = to.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.looksLikePhone(trimmed) { return [Recipient(label: trimmed, value: trimmed)] }
        if forMessage, Self.looksLikeEmail(trimmed) { return [Recipient(label: trimmed, value: trimmed)] }
        guard await contactsAccess() else { return [] }
        nonisolated(unsafe) let store = contacts
        return await Self.lookup(name: trimmed, store: store, includeEmail: forMessage)
    }

    private func contactsAccess() async -> Bool {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited: return true
        case .notDetermined: return (try? await contacts.requestAccess(for: .contacts)) ?? false
        default: return false
        }
    }

    nonisolated private static func lookup(name: String, store: CNContactStore, includeEmail: Bool) async -> [Recipient] {
        nonisolated(unsafe) let store = store
        return await Task.detached(priority: .userInitiated) {
            let keys: [CNKeyDescriptor] = [
                CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                CNContactPhoneNumbersKey as CNKeyDescriptor,
                CNContactEmailAddressesKey as CNKeyDescriptor,
            ]
            let predicate = CNContact.predicateForContacts(matchingName: name)
            guard let found = try? store.unifiedContacts(matching: predicate, keysToFetch: keys) else { return [] }
            var out: [Recipient] = []
            for contact in found.prefix(5) {
                let display = CNContactFormatter.string(from: contact, style: .fullName) ?? name
                for phone in contact.phoneNumbers {
                    let label = phone.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? "phone"
                    out.append(Recipient(label: "\(display), \(label)", value: phone.value.stringValue))
                }
                if includeEmail {
                    for email in contact.emailAddresses {
                        out.append(Recipient(label: "\(display), email", value: email.value as String))
                    }
                }
            }
            return out
        }.value
    }

    // MARK: Parsing helpers

    nonisolated static func looksLikePhone(_ text: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "+0123456789 ()-.")
        let digits = text.filter(\.isNumber).count
        return digits >= 3 && text.unicodeScalars.allSatisfy(allowed.contains)
    }

    nonisolated static func looksLikeEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@")
        return parts.count == 2 && parts[1].contains(".") && !text.contains(" ")
    }

    /// Digits with an optional leading "+".
    nonisolated static func dialable(_ number: String) -> String {
        let trimmed = number.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.filter { $0.isASCII && $0.isNumber }
        return trimmed.hasPrefix("+") ? "+" + digits : digits
    }
}
