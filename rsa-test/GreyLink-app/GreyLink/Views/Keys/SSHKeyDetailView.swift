// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct SSHKeyDetailView: View {
    @EnvironmentObject private var keys: SSHKeyStore
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var credentials: CredentialStore
    @Environment(\.dismiss) private var dismiss
    let keyID: UUID

    @State private var name = ""
    @State private var installing = false
    @State private var confirmCopyPrivate = false
    @State private var confirmDelete = false
    @State private var assigning = false

    var body: some View {
        if let key = keys.key(id: keyID) {
            form(key)
        } else {
            ContentUnavailableView("Key deleted", systemImage: "key.slash")
        }
    }

    private func form(_ key: SSHKeyItem) -> some View {
        let usedByConnections = connections.sorted.filter { $0.sshKeyID == key.id }
        let usedByLogins = credentials.sorted.filter { $0.sshKeyID == key.id }

        return Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit { keys.rename(id: key.id, to: name) }
                    .submitLabel(.done)
            }

            Section {
                PublicKeyCard(key: key)
            } header: {
                Text("Public Key")
            } footer: {
                Text("Copy or share this line and add it to ~/.ssh/authorized_keys on the server, or let GreyLink install it for you.")
            }

            Section {
                Button { installing = true } label: {
                    Label("Install on Server…", systemImage: "server.rack")
                }
                Button { assigning = true } label: {
                    Label("Use for a Connection…", systemImage: "link")
                }
            } footer: {
                Text("Install on Server signs in once with the connection's password and appends the key to ~/.ssh/authorized_keys.")
            }

            Section {
                LabeledContent("Type", value: key.typeDisplay)
                LabeledContent("Fingerprint") {
                    Text(key.fingerprint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                LabeledContent("Origin", value: key.origin == .generated ? "Generated in GreyLink" : "Imported")
                LabeledContent("Created", value: key.createdAt.formatted(date: .abbreviated, time: .shortened))
            } header: {
                Text("Details")
            } footer: {
                if let note = SSHKeys.rsaNote(publicKeyLine: key.publicKeyLine) { Text(note) }
            }

            Section("Used By") {
                if usedByConnections.isEmpty && usedByLogins.isEmpty {
                    Text("Not used yet").foregroundStyle(Theme.secondaryText)
                }
                ForEach(usedByConnections) { c in
                    HStack {
                        Label(c.name, systemImage: c.kind.systemImage)
                        Spacer()
                        Button("Remove") { connections.setKey(nil, for: c.id) }
                            .font(.caption).buttonStyle(.borderless)
                    }
                }
                ForEach(usedByLogins) { l in
                    Label("Login: \(l.displayTitle)", systemImage: "person.badge.key")
                }
            }

            Section {
                Button { confirmCopyPrivate = true } label: {
                    Label("Copy Private Key…", systemImage: "lock.doc")
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete Key", systemImage: "trash")
                }
            }
        }
        .navigationTitle(key.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: key.publicKeyLine) { Label("Share Public Key", systemImage: "square.and.arrow.up") }
            }
        }
        .onAppear { name = key.name }
        .onDisappear { if name != key.name { keys.rename(id: key.id, to: name) } }
        .sheet(isPresented: $installing) {
            KeyInstallView(key: key)
        }
        .sheet(isPresented: $assigning) {
            AssignKeyView(key: key)
        }
        .confirmationDialog("Copy the private key?", isPresented: $confirmCopyPrivate, titleVisibility: .visible) {
            Button("Copy for 60 Seconds") {
                if let text = keys.privateKeyText(id: key.id) {
                    UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]],
                                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                }
            }
        } message: {
            Text("Anyone with the private key can sign in as you. It stays on this device's clipboard for 60 seconds and isn't shared with your other devices.")
        }
        .confirmationDialog("Delete “\(key.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Key", role: .destructive) {
                keys.delete(id: key.id, connections: connections, credentials: credentials)
                dismiss()
            }
        } message: {
            Text("Connections and logins using this key will stop using it.")
        }
    }
}

/// Pick connections that should sign in with this key.
private struct AssignKeyView: View {
    @EnvironmentObject private var connections: ConnectionStore
    @Environment(\.dismiss) private var dismiss
    let key: SSHKeyItem

    var body: some View {
        NavigationStack {
            List {
                let candidates = connections.sorted.filter { $0.kind != .rdp }
                if candidates.isEmpty {
                    Text("No SSH or SCP connections yet.").foregroundStyle(Theme.secondaryText)
                }
                ForEach(candidates) { c in
                    Button {
                        connections.setKey(c.sshKeyID == key.id ? nil : key.id, for: c.id)
                    } label: {
                        HStack {
                            ProtocolIcon(kind: c.kind, size: 28)
                            VStack(alignment: .leading) {
                                Text(c.name)
                                Text(c.addressDescription).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            Spacer()
                            if c.sshKeyID == key.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Use “\(key.name)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Installs the public key on a chosen server, like ssh-copy-id.
struct KeyInstallView: View {
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var credentials: CredentialStore
    @EnvironmentObject private var knownHosts: KnownHostsStore
    @Environment(\.dismiss) private var dismiss
    let key: SSHKeyItem

    @State private var connectionID: UUID?
    @State private var useAfterwards = true
    @State private var model: KeyInstallModel?

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    KeyInstallProgress(model: model, useAfterwards: useAfterwards) { dismiss() }
                } else {
                    chooser
                }
            }
            .navigationTitle("Install Public Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model == nil ? "Cancel" : "Close") { model?.disconnect(); dismiss() }
                }
            }
        }
    }

    private var chooser: some View {
        let candidates = connections.sorted.filter { $0.kind != .rdp }
        return Form {
            Section {
                Picker("Server", selection: $connectionID) {
                    Text("Choose…").tag(UUID?.none)
                    ForEach(candidates) { c in
                        Text("\(c.name) — \(c.addressDescription)").tag(UUID?.some(c.id))
                    }
                }
                Toggle("Use this key for the connection afterwards", isOn: $useAfterwards)
            } footer: {
                Text("GreyLink signs in once with a password (the saved one, or you'll be asked) and adds “\(key.name)” to ~/.ssh/authorized_keys.")
            }
            Section {
                Button {
                    guard let id = connectionID, let c = connections.connection(id: id) else { return }
                    let m = KeyInstallModel(key: key, connection: c, credentials: credentials,
                                            knownHosts: knownHosts, connections: connections)
                    model = m
                    m.start()
                } label: {
                    Label("Install Key", systemImage: "square.and.arrow.down.on.square")
                }
                .disabled(connectionID == nil)
            }
            if candidates.isEmpty {
                Text("Add an SSH or SCP connection first.").foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

private struct KeyInstallProgress: View {
    @EnvironmentObject private var connections: ConnectionStore
    @ObservedObject var model: KeyInstallModel
    let useAfterwards: Bool
    var onDone: () -> Void

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let outcome = model.outcome {
                Panel {
                    VStack(spacing: 14) {
                        switch outcome {
                        case .added, .alreadyPresent:
                            Image(systemName: "checkmark.seal.fill").font(.largeTitle).foregroundStyle(.green)
                            Text(outcome == .added ? "Key installed" : "Key was already installed").font(.headline)
                            Text(useAfterwards
                                 ? "\(model.connection.name) will now sign in with “\(model.keyItem.name)”."
                                 : "You can now choose “\(model.keyItem.name)” for \(model.connection.name).")
                                .font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        case .failed(let message):
                            Image(systemName: "xmark.octagon.fill").font(.largeTitle).foregroundStyle(.red)
                            Text("Couldn't install the key").font(.headline)
                            Text(message).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                        }
                        Button("Done") { model.disconnect(); onDone() }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(.black)
                    }
                }
                .padding()
            } else {
                SSHStatusOverlay(model: model) { model.disconnect(); onDone() }
                    .padding()
            }
        }
        .hostKeyPrompt(for: model)
        .onChange(of: model.outcome) { _, outcome in
            guard useAfterwards else { return }
            if outcome == .added || outcome == .alreadyPresent {
                connections.setKey(model.keyItem.id, for: model.connection.id)
            }
        }
    }
}
