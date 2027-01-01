import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var meshToken = ""
    @State private var githubToken = ""
    @State private var baseURL = ""
    @State private var githubProblem: String?

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    TextField(MeshClient.baseURLPlaceholder, text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveBaseURL)
                        .accessibilityLabel("Mesh address")
                    if !baseURL.isEmpty, MeshClient.endpoint(base: baseURL) == nil {
                        Text("Use an https address, like \(MeshClient.baseURLPlaceholder).")
                            .font(.footnote).foregroundStyle(.red)
                    }
                    SecureField(model.settings.hasMeshToken ? "Token saved (paste to replace)" : "Device token",
                                text: $meshToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Mesh device token")
                        .accessibilityIdentifier("meshToken")
                    if model.settings.hasMeshToken {
                        Button("Remove token", role: .destructive) { model.settings.setToken(.meshToken, nil) }
                    }
                } header: {
                    Text("Mesh")
                } footer: {
                    Text("Your Mesh server's tailnet address. Requests go to \(MeshClient.endpoint(base: baseURL)?.absoluteString ?? "…"). The token is kept in this iPhone's Keychain.")
                }

                Section {
                    SecureField(model.settings.hasGitHubToken ? "Token saved (paste to replace)" : "Optional read-only token",
                                text: $githubToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("GitHub token")
                        .onChange(of: githubToken) { _, value in githubProblem = AppSettings.githubTokenProblem(value) }
                    if let githubProblem {
                        Text(githubProblem).font(.footnote).foregroundStyle(.red)
                    }
                    if model.settings.hasGitHubToken {
                        Button("Remove GitHub token", role: .destructive) { model.settings.setToken(.githubToken, nil) }
                    }
                } header: {
                    Text("GitHub")
                } footer: {
                    Text("A fine-grained token with read-only access to pull requests, checks and metadata lets Mesh see private repos. Classic tokens are refused.")
                }

                Section("Context Mesh may use") {
                    Toggle("Calendar", isOn: $settings.useCalendar)
                    Toggle("Reminders", isOn: $settings.useReminders)
                    Toggle("GitHub", isOn: $settings.useGitHub)
                }

                Section("Voice") {
                    Picker("Language", selection: $settings.language) {
                        ForEach(AppSettings.SpeechLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Speak replies", isOn: $settings.speakReplies)
                }

                Section {
                    Button("Start a new conversation") { model.resetConversation() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save()
                        dismiss()
                    }
                    .accessibilityIdentifier("settingsDone")
                }
            }
            .onAppear { baseURL = model.settings.baseURL }
            .onDisappear(perform: save)
        }
    }

    private func saveBaseURL() {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if MeshClient.endpoint(base: trimmed) != nil { model.settings.baseURL = trimmed }
    }

    private func save() {
        saveBaseURL()
        if !meshToken.isEmpty { model.settings.setToken(.meshToken, meshToken) }
        if !githubToken.isEmpty, AppSettings.githubTokenProblem(githubToken) == nil {
            model.settings.setToken(.githubToken, githubToken)
        }
        meshToken = ""
        githubToken = ""
    }
}
