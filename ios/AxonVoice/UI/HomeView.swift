import SwiftUI

/// The one screen: state, live transcript or the latest caption, action cards, and the
/// big mic. It is deliberately not a chat; history lives in the optional Recent sheet.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(LaunchRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    @State private var showRecent = false
    @State private var showKeyboard = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 0) {
                if let notice = model.notice {
                    NoticeBanner(notice: notice, retry: retryAction)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        StatusArea()
                        ActionGrid(actions: model.visibleActions, isQuick: model.reply == nil) { action in
                            model.tap(action)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)

                MicButton()
                    .padding(.vertical, 8)
            }
            .animation(reduceMotion ? nil : .default, value: model.notice)
            .animation(reduceMotion ? nil : .snappy, value: model.phase)
            .navigationTitle("Mesh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showRecent = true } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("Recent")
                        .disabled(model.recent.isEmpty)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showKeyboard = true } label: { Image(systemName: "keyboard") }
                        .accessibilityLabel("Type instead")
                        .accessibilityIdentifier("typeInstead")
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .accessibilityIdentifier("settings")
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showRecent) { RecentSheet() }
            .sheet(isPresented: $showKeyboard) { KeyboardSheet() }
            .sheet(item: $model.pendingConfirmation) { action in ConfirmActionSheet(action: action) }
            .sheet(item: $model.composeRequest) { draft in
                MessageComposeView(draft: draft).ignoresSafeArea()
            }
            .fullScreenCover(item: $model.safariURL) { target in
                SafariView(url: target.url).ignoresSafeArea()
            }
            .confirmationDialog(model.choice.map { "Which \($0.name)?" } ?? "",
                                isPresented: Binding(get: { model.choice != nil }, set: { if !$0 { model.choice = nil } }),
                                titleVisibility: .visible, presenting: model.choice) { choice in
                ForEach(choice.candidates) { candidate in
                    Button(candidate.label) { model.choose(candidate, for: choice) }
                }
            }
            .overlay(alignment: .bottom) { ToastView() }
        }
        .sensoryFeedback(trigger: model.phase) { old, new in
            switch (old, new) {
            case (_, .listening): .start
            case (.listening, .thinking): .stop
            case (.thinking, .speaking), (.thinking, .idle): .success
            default: nil
            }
        }
        .onAppear {
            model.startMonitoring()
            consumeLaunchRequest()
        }
        .onChange(of: router.revision) { consumeLaunchRequest() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, model.phase == .listening || model.phase == .speaking { model.cancelAll() }
        }
        .onOpenURL { url in
            if url.scheme == "axonvoice", url.host() == "listen" { router.requestPrompt() }
        }
    }

    private var retryAction: (() -> Void)? {
        guard let request = model.lastRequest else { return nil }
        return { model.send(request) }
    }

    private func consumeLaunchRequest() {
        switch router.consume() {
        case .listen?: model.listenFromIntent()
        case .prompt?: model.promptFromLink()
        case nil: break
        }
    }
}

// MARK: - Status

private struct StatusArea: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PhaseLabel()
            switch model.phase {
            case .listening:
                Text(model.liveTranscript.isEmpty ? "Listening…" : model.liveTranscript)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(model.liveTranscript.isEmpty ? .secondary : .primary)
                    .accessibilityIdentifier("liveTranscript")
            case .thinking:
                if !model.liveTranscript.isEmpty {
                    Text(model.liveTranscript)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                ThinkingIndicator()
            case .idle, .speaking:
                if model.promptToTalk {
                    Text("Tap to talk")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("tapToTalk")
                } else if let reply = model.reply {
                    if let request = model.lastRequest {
                        Text(request)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .accessibilityLabel("You asked: \(request)")
                    }
                    Text(reply.say)
                        .font(.title2.weight(.semibold))
                        .accessibilityIdentifier("say")
                    if let show = reply.show, !show.isEmpty {
                        Text(show)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("show")
                    }
                } else {
                    Text("Hold the mic and talk, or tap it once and speak.")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

private struct PhaseLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let (text, symbol, color): (String, String, Color) = switch model.phase {
        case .idle: ("Ready", "circle.fill", .secondary)
        case .listening: ("Listening", "waveform", .red)
        case .thinking: ("Thinking", "ellipsis", .orange)
        case .speaking: ("Speaking", "speaker.wave.2.fill", .accentColor)
        }
        Label(text, systemImage: symbol)
            .font(.headline)
            .foregroundStyle(color)
            .symbolEffect(.variableColor.iterative,
                          isActive: !reduceMotion && (model.phase == .listening || model.phase == .speaking))
            .accessibilityIdentifier("phase")
            .accessibilityValue(text)
    }
}

private struct ThinkingIndicator: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = model.thinkingSince.map { context.date.timeIntervalSince($0) } ?? 0
            HStack(spacing: 12) {
                ProgressView().controlSize(.large)
                VStack(alignment: .leading) {
                    Text("Thinking…").font(.title3.weight(.semibold))
                    if elapsed > 4 {
                        Text("The first answer can take about 15 seconds.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("thinking")
        }
    }
}

// MARK: - Banner and toast

private struct NoticeBanner: View {
    let notice: AppModel.Notice
    let retry: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.subheadline)
            }
            Spacer(minLength: 0)
            if let retry, notice != .offline {
                Button("Retry", action: retry).buttonStyle(.bordered)
            }
        }
        .padding()
        .background(.orange.opacity(0.18), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notice")
    }

    private var symbol: String {
        switch notice {
        case .offline: "wifi.slash"
        case .unreachable: "network.slash"
        case .problem: "exclamationmark.triangle"
        }
    }

    private var title: String {
        switch notice {
        case .offline: "You're offline"
        case .unreachable: "Can't reach Mesh"
        case .problem: "Something went wrong"
        }
    }

    private var message: String {
        switch notice {
        case .offline: "Connect to the internet and Tailscale to talk to Mesh."
        case .unreachable: "Your Mesh host isn't answering. Check that Tailscale is connected on this iPhone."
        case .problem(let text): text
        }
    }
}

private struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.thinMaterial, in: .capsule)
                .padding(.bottom, 200)
                .transition(.opacity)
                .accessibilityIdentifier("toast")
                .task(id: toast) {
                    UIAccessibility.post(notification: .announcement, argument: toast)
                    try? await Task.sleep(for: .seconds(2.5))
                    model.toast = nil
                }
        }
    }
}
