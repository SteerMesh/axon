import MessageUI
import SafariServices
import SwiftUI

/// Confirm sheet for `create_reminder`, `create_event` and `copy`: nothing is written to
/// EventKit or the clipboard until the user taps Add or Copy.
struct ConfirmActionSheet: View {
    let action: PAAction
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                switch action.kind {
                case .createReminder(let title, let due, let notes):
                    Section("Reminder") {
                        LabeledContent("Title", value: title)
                        if let due {
                            LabeledContent("Due", value: due.formatted(date: .abbreviated, time: .shortened))
                            LabeledContent("Alert", value: "At the due time")
                        }
                        LabeledContent("List", value: "Your default Reminders list")
                        if let notes, !notes.isEmpty { LabeledContent("Notes", value: notes) }
                    }
                case .createEvent(let title, let start, let end, let location, let notes):
                    Section("Event") {
                        LabeledContent("Title", value: title)
                        LabeledContent("Starts", value: start.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Ends", value: end.formatted(date: .abbreviated, time: .shortened))
                        if let location, !location.isEmpty { LabeledContent("Location", value: location) }
                        if let notes, !notes.isEmpty { LabeledContent("Notes", value: notes) }
                        LabeledContent("Calendar", value: "Your default calendar")
                    }
                case .copy(let text):
                    Section("Text to copy") {
                        Text(text)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("copyText")
                    }
                default:
                    EmptyView()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCopy ? "Copy" : "Add") {
                        saving = true
                        Task {
                            await model.confirm(action)
                            dismiss()
                        }
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("confirmAdd")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var isCopy: Bool {
        if case .copy = action.kind { return true }
        return false
    }

    private var title: String {
        switch action.kind {
        case .createEvent: "Add event?"
        case .copy: "Copy text?"
        default: "Add reminder?"
        }
    }
}

/// The system Messages compose sheet. The user reviews and sends.
struct MessageComposeView: UIViewControllerRepresentable {
    let draft: MessageDraft
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: { dismiss() }) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.recipients = [draft.recipient]
        controller.body = draft.body
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let dismiss: @MainActor @Sendable () -> Void
        init(dismiss: @escaping @MainActor @Sendable () -> Void) { self.dismiss = dismiss }

        nonisolated func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                                      didFinishWith result: MessageComposeResult) {
            let dismiss = self.dismiss
            Task { @MainActor in dismiss() }
        }
    }
}

/// In-app Safari, so universal links for github.com and friends stay in this app.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        return SFSafariViewController(url: url, configuration: configuration)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// The last few exchanges, for reference only (the main screen is not a chat).
struct RecentSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.recent) { turn in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(turn.request).font(.headline)
                        Text(turn.say).font(.body).foregroundStyle(.secondary)
                        Text(turn.at, style: .time).font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
                Section {
                    Button("Start over", role: .destructive) {
                        model.resetConversation()
                        dismiss()
                    }
                } footer: {
                    Text("Mesh remembers the last \(ConversationHistory.maxTurns) messages for follow-ups. Starting over forgets them.")
                }
            }
            .navigationTitle("Recent")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Keyboard fallback for when speaking aloud isn't possible.
struct KeyboardSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Ask Mesh", text: $text, axis: .vertical)
                    .font(.title3)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .accessibilityIdentifier("typedRequest")
                Spacer()
            }
            .padding()
            .navigationTitle("Type a request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send", action: send)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("sendTyped")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }

    private func send() {
        let request = text
        dismiss()
        model.send(request)
    }
}
