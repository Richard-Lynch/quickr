import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// App settings (`/settings`): the server and switching it, the Cloudflare Access token, reminders,
/// offline and sync, resetting this iPhone's copy, feedback from every source (`Settings/Feedback`), and
/// about with the licences (`Settings/App`).
struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var permission = NotificationPermission()
    @State private var reset: ResetFlow?
    @State private var changingServer: ServerSetup?
    @State private var editingToken = false
    @State private var token: AccessCredentials?
    @State private var tokenError: String?

    var body: some View {
        List {
            serverSection
            accessSection
            AppAppearanceSection()
            Section {
                NotificationExplainer(permission: permission)
                    .padding(.vertical, 4)
                if permission.status == .allowed, let push = environment.push { PushDeviceRow(push: push) }
                Toggle("Live Activities", isOn: liveActivities)
                    .font(.qr(.body))
                    .accessibilityIdentifier("settings.liveActivities")
            } footer: {
                Text("A timed topic’s run on the Lock Screen and in the Dynamic Island.")
            }
            AppSyncSection()
            if let reset { ResetSection(flow: reset) }
            if let session = environment.session, session.feedback != nil {
                Section("Feedback") {
                    NavigationLink("Feedback") { FeedbackListView(session: session) }
                        .accessibilityIdentifier("settings.feedback")
                }
            }
            RhythmTrackSetting()
            AppAboutSection()
        }
        .listStyle(.insetGrouped)
        .tint(.qr.accentStrong)
        .scrollContentBackground(.hidden)
        .qrPaperBackground()
        .navigationTitle("Settings")
        .task {
            if reset == nil, let session = environment.session { reset = ResetFlow(session: session) }
            await loadToken()
        }
        .sheet(item: $changingServer) { setup in
            NavigationStack {
                ScrollView {
                    ServerForm(setup: setup, connectLabel: "Switch").padding(20)
                }
                .qrPaperBackground()
                .navigationTitle("Change server")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { changingServer = nil } }
                }
                .onChange(of: setup.state) { _, state in
                    if case .connected = state {
                        changingServer = nil
                        Task { await loadToken() }
                    }
                }
            }
        }
        .sheet(isPresented: $editingToken, onDismiss: reloadToken) {
            AccessTokenEditor(credentials: environment.credentials, target: tokenTarget, current: token)
        }
    }

    /// Off ends every Live Activity now and stops new ones (timers.md §10.3).
    private var liveActivities: Binding<Bool> {
        Binding(get: { environment.settings.liveActivities }, set: { environment.setLiveActivities($0) })
    }

    // MARK: - Server

    private var serverSection: some View {
        Section {
            LabeledContent("Address") {
                Text(environment.settings.serverURL?.absoluteString ?? "Not set")
                    .textSelection(.enabled)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("settings.serverURL")
            }
            LabeledContent("Status", value: status)
            if environment.clientUpdate.serverIsBehind {
                Label {
                    Text(ClientUpdate.serverBehindMessage).font(.qr(.footnote)).foregroundStyle(.qr.inkSoft)
                } icon: {
                    QIcon.info.view(size: 16, weight: .bold).foregroundStyle(.qr.info)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.serverBehind")
            }
            Button("Change server…") {
                guard let session = environment.session else { return }
                changingServer = ServerSetup(
                    session: session, settings: environment.settings, credentials: environment.credentials)
            }
            .disabled(environment.session == nil)
            .accessibilityIdentifier("settings.changeServer")
        } header: {
            Text("Server")
        } footer: {
            Text("Each server keeps its own data on this iPhone. Switching back picks up where you left off.")
        }
    }

    private var status: String {
        switch environment.session?.phase {
        case .ready: "Connected"
        case .noServer: "No server"
        case .failed(let message): "Error: \(message)"
        case .starting, nil: "Starting…"
        }
    }

    // MARK: - Cloudflare Access

    private var accessSection: some View {
        Section {
            if let token {
                LabeledContent("Client ID") {
                    Text(token.clientId).font(.qr(.monoCaption)).textSelection(.enabled)
                }
                .accessibilityIdentifier("settings.accessClientId")
                LabeledContent("Client Secret", value: "Stored in the Keychain")
                Button("Replace token…") { editingToken = true }
                Button("Remove token", role: .destructive) { Task { await removeToken() } }
                    .accessibilityIdentifier("settings.removeToken")
            } else {
                Text("None. Only needed when the server is behind Cloudflare Access.")
                    .foregroundStyle(.qr.muted)
                Button("Add service token…") { editingToken = true }
                    .accessibilityIdentifier("settings.addToken")
            }
            if let tokenError {
                Text(tokenError).foregroundStyle(QuickrTone.danger.foreground)
                    .qrAnnouncesError(tokenError)
            }
        } header: {
            Text("Cloudflare Access")
        } footer: {
            Text(
                "For this server only: sent with its requests as CF-Access-Client-Id and CF-Access-Client-Secret. Never synced or shared."
            )
        }
    }

    /// The server whose token this section shows and edits.
    private var tokenTarget: TokenTarget? {
        if let serverId = environment.session?.binding?.serverId { return .server(serverId) }
        return environment.settings.serverURL.map(TokenTarget.address)
    }

    private func reloadToken() {
        Task { await loadToken() }
    }

    private func loadToken() async {
        guard let credentials = environment.credentials, let target = tokenTarget else {
            token = nil
            return
        }
        do {
            token = try await target.load(from: credentials)
            tokenError = environment.credentialsIssue
        } catch {
            tokenError = "Couldn’t read the Keychain: \(error)"
        }
    }

    /// Removes this server's token only.
    private func removeToken() async {
        guard let credentials = environment.credentials, let target = tokenTarget else { return }
        do {
            try await target.save(nil, to: credentials)
            await loadToken()
        } catch {
            tokenError = "Couldn’t remove the token: \(error)"
        }
    }
}

/// Enter or replace the Cloudflare Access service token.
private struct AccessTokenEditor: View {
    let credentials: KeychainAccessCredentials?
    let target: TokenTarget?
    @State private var clientId: String
    @State private var clientSecret = ""
    @State private var error: String?
    /// Counts Save taps, so the same error twice is read twice.
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    init(credentials: KeychainAccessCredentials?, target: TokenTarget?, current: AccessCredentials?) {
        self.credentials = credentials
        self.target = target
        _clientId = State(initialValue: current?.clientId ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Labelled for Password AutoFill (webcredentials: the server's domain), which may
                    // offer to save them too; the app's own copy is only ever the Keychain's.
                    TextField("Client ID (….access)", text: $clientId)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Client ID")
                        .accessibilityInputLabels(["Client ID"])
                        .accessibilityIdentifier("token.clientId")
                    SecureField("Client Secret", text: $clientSecret)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("token.clientSecret")
                } footer: {
                    Text("From Cloudflare Zero Trust ▸ Access ▸ Service Auth. Stored only in this iPhone’s Keychain.")
                        .accessibilityLabel(
                            "From Cloudflare Zero Trust, Access, Service Auth. Stored only in this iPhone’s Keychain.")
                }
                if let error {
                    Text(error).foregroundStyle(QuickrTone.danger.foreground)
                        .qrAnnouncesError(error, trigger: attempt)
                }
            }
            .navigationTitle("Service token")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("token.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.accessibilityIdentifier("token.save")
                }
            }
        }
    }

    private func save() async {
        attempt += 1
        switch AccessCredentials.validated(clientId: clientId, clientSecret: clientSecret) {
        case .success(let token?):
            guard let credentials, let target else {
                error = "Connect to a server first."
                return
            }
            do {
                // Closes once the Keychain write has finished; a failed save keeps the sheet, and the
                // secret, with the error. iOS or a password manager may offer to save the token as
                // the sheet goes ("Save Password?"): the user's choice.
                try await target.save(token, to: credentials)
                dismiss()
            } catch {
                self.error = "Couldn’t save the token: \(error)"
            }
        case .success(nil):
            error = AccessCredentials.Problem.missingClientId.description
        case .failure(let problem):
            error = problem.description
        }
    }
}

extension ServerSetup: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// Whose token Settings shows and edits: the active server's (by id), or, before a store is
/// bound, the configured address's.
enum TokenTarget: Equatable {
    case server(String)
    case address(URL)

    func load(from credentials: KeychainAccessCredentials) async throws -> AccessCredentials? {
        switch self {
        case .server(let id): try credentials.stored(serverId: id)
        case .address(let url): try await credentials.stored(for: url)
        }
    }

    func save(_ token: AccessCredentials?, to credentials: KeychainAccessCredentials) async throws {
        switch self {
        case .server(let id): try credentials.save(token, serverId: id)
        case .address(let url): try await credentials.save(token, for: url)
        }
    }
}
