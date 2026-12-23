// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// Create or edit a saved connection.
struct ConnectionEditorView: View {
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var credentials: CredentialStore
    @Environment(\.dismiss) private var dismiss

    private let isNew: Bool
    private let onSave: ((Connection) -> Void)?
    @State private var draft: Connection
    @State private var portText: String
    @State private var showNewCredential = false

    init(connection: Connection?, onSave: ((Connection) -> Void)? = nil) {
        isNew = connection == nil
        self.onSave = onSave
        let initial = connection ?? Connection()
        _draft = State(initialValue: initial)
        _portText = State(initialValue: String(initial.port))
    }

    private func macroBinding(_ i: Int) -> Binding<String> {
        Binding(get: { draft.macros.indices.contains(i) ? draft.macros[i] : "" },
                set: { value in
                    while draft.macros.count < Connection.macroCount { draft.macros.append("") }
                    draft.macros[i] = value
                })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    TextField("Name (e.g. Prod Web 01)", text: $draft.name)
                        .textInputAutocapitalization(.words)
                    Picker("Protocol", selection: $draft.kind) {
                        ForEach(ConnectionProtocol.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    TextField("Host name or IP address", text: $draft.host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("\(draft.kind.defaultPort)", text: $portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 120)
                    }
                }

                Section {
                    Picker("Login", selection: $draft.credentialID) {
                        Text("Ask each time").tag(UUID?.none)
                        ForEach(credentials.sorted) { credential in
                            Label("\(credential.displayTitle) · \(credential.username)",
                                  systemImage: credential.method.systemImage)
                                .tag(UUID?.some(credential.id))
                        }
                    }
                    Button {
                        showNewCredential = true
                    } label: {
                        Label("New Login…", systemImage: "plus")
                    }
                } header: {
                    Text("Login")
                } footer: {
                    Text(draft.kind == .rdp
                         ? "The username is passed to the RDP client. The password can be copied from the session screen."
                         : "Passwords are stored in the iOS Keychain.")
                }

                if draft.kind != .rdp {
                    Section {
                        SSHKeyPickerRows(selection: $draft.sshKeyID, noneLabel: keyNoneLabel)
                    } header: {
                        Text("SSH Key")
                    } footer: {
                        Text(draft.sshKeyID == nil
                             ? "Choose a key to sign in with it. The username comes from the login above, or you'll be asked for it."
                             : "GreyLink signs in with this key. Copy its public key into ~/.ssh/authorized_keys on the server, or use SSH Keys › Install on Server.")
                    }
                }

                if draft.kind != .rdp {
                    Section {
                        Picker("Keepalive", selection: $draft.keepAliveSeconds) {
                            Text("Off").tag(0)
                            Text("Every 15 seconds").tag(15)
                            Text("Every 30 seconds").tag(30)
                            Text("Every 60 seconds").tag(60)
                            Text("Every 2 minutes").tag(120)
                        }
                    } footer: {
                        Text(draft.keepAliveSeconds == 0
                             ? "No keepalives: an idle session may be dropped by routers, firewalls or the server."
                             : "Keeps idle sessions from being dropped by routers and firewalls. If the server misses 3 in a row (\(draft.keepAliveSeconds * 3) seconds), the session shows as disconnected so you can reconnect. iOS pauses GreyLink in the background, so keepalives only run while it's open.")
                    }
                }

                if draft.kind == .scp {
                    Section("SCP") {
                        TextField("Remote folder", text: $draft.scpRemoteDirectory)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                if draft.kind == .rdp {
                    Section("Remote Desktop") {
                        TextField("Domain (optional)", text: $draft.rdp.domain)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        TextField("RD Gateway (optional)", text: $draft.rdp.gateway)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Picker("Resolution", selection: $draft.rdp.resolution) {
                            ForEach(RDPOptions.Resolution.allCases) { Text($0.displayName).tag($0) }
                        }
                        Toggle("Admin (console) session", isOn: $draft.rdp.adminSession)
                    }

                    Section {
                        Picker("Display", selection: $draft.rdp.screenMode) {
                            ForEach(RDPOptions.ScreenMode.allCases) { Text($0.displayName).tag($0) }
                        }
                        Toggle("Share clipboard", isOn: $draft.rdp.redirectClipboard)
                        Toggle("Play sound on this device", isOn: $draft.rdp.playAudioOnDevice)
                    } header: {
                        Text("When Opened in Windows App")
                    } footer: {
                        Text("GreyLink runs RDP sessions itself. These options apply only if Settings › Open RDP in Windows App is on.")
                    }
                }

                if draft.kind == .ssh {
                    TerminalThemeSection(theme: $draft.terminalTheme)
                }

                if draft.kind == .ssh {
                    Section {
                        ForEach(0..<Connection.macroCount, id: \.self) { i in
                            TextField("Macro \(i + 1)", text: macroBinding(i), axis: .vertical)
                                .font(.system(.body, design: .monospaced))
                                .lineLimit(1...5)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    } header: {
                        Text("Macros")
                    } footer: {
                        Text("Text you can paste into this connection's SSH sessions: it appears wherever Paste does. End a macro with a new line (Return) to run it as a command when pasted. Global macros (Settings › Global Macros) are listed after these.")
                    }
                }

                Section("Other") {
                    Toggle("Favorite", isOn: $draft.isFavorite)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(2...6)
                }
            }
            .navigationTitle(isNew ? "New Connection" : "Edit Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!isValid)
                }
            }
            .onChange(of: draft.kind) { oldKind, newKind in
                if Int(portText) == oldKind.defaultPort || portText.isEmpty {
                    portText = String(newKind.defaultPort)
                }
            }
            .sheet(isPresented: $showNewCredential) {
                CredentialEditorView(credential: nil) { saved in
                    draft.credentialID = saved.id
                }
            }
        }
    }

    private var keyNoneLabel: String {
        if let c = credentials.credential(id: draft.credentialID), c.method == .privateKey,
           let key = SSHKeyStore.shared.key(id: c.sshKeyID) {
            return "Login's key (\(key.name))"
        }
        return "None (use password)"
    }

    private var isValid: Bool {
        var probe = draft
        probe.port = Int(portText) ?? 0
        return probe.isValid
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.port = Int(portText) ?? draft.kind.defaultPort
        if draft.kind == .rdp { draft.sshKeyID = nil }
        connections.upsert(draft)
        onSave?(draft)
        dismiss()
    }
}
