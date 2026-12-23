// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI
import UniformTypeIdentifiers

/// The SSH key library.
struct SSHKeyListView: View {
    @EnvironmentObject private var keys: SSHKeyStore
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var credentials: CredentialStore

    @State private var generating = false
    @State private var importText: String?
    @State private var choosingFile = false
    @State private var deleting: SSHKeyItem?
    @State private var fileError: String?

    var body: some View {
        List {
            if keys.keys.isEmpty {
                ContentUnavailableView {
                    Label("No SSH keys", systemImage: "key.viewfinder")
                } description: {
                    Text("Generate a key on this device, or paste / import an existing private key. Then pick it in any SSH or SCP connection.")
                } actions: {
                    Button("Generate New Key") { generating = true }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                    Button("Paste Private Key") { importText = UIPasteboard.general.string ?? "" }
                        .buttonStyle(.bordered)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(keys.sorted) { key in
                        NavigationLink {
                            SSHKeyDetailView(keyID: key.id)
                        } label: {
                            KeyRow(key: key, usage: usageCount(key))
                        }
                        .contextMenu {
                            Button { copyPublicKey(key) } label: { Label("Copy Public Key", systemImage: "doc.on.doc") }
                            ShareLink(item: key.publicKeyLine) { Label("Share Public Key", systemImage: "square.and.arrow.up") }
                            Divider()
                            Button(role: .destructive) { deleting = key } label: { Label("Delete", systemImage: "trash") }
                        }
                        .swipeActions(edge: .leading) {
                            Button { copyPublicKey(key) } label: { Label("Copy", systemImage: "doc.on.doc") }
                                .tint(.gray)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { deleting = key } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                } footer: {
                    Text("Private keys never leave this device's Keychain. Swipe right on a key to copy its public key.")
                }
            }
            if let fileError {
                Label(fileError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .navigationTitle("SSH Keys")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { generating = true } label: { Label("Generate New Key", systemImage: "wand.and.stars") }
                    Button { importText = UIPasteboard.general.string ?? "" } label: {
                        Label("Paste Private Key", systemImage: "doc.on.clipboard")
                    }
                    Button { choosingFile = true } label: { Label("Import Key File…", systemImage: "doc.badge.plus") }
                } label: {
                    Label("Add Key", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $generating) {
            SSHKeyGenerateView()
        }
        .sheet(isPresented: Binding(get: { importText != nil }, set: { if !$0 { importText = nil } })) {
            SSHKeyImportView(initialText: importText ?? "")
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data, .text, .item]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    fileError = nil
                    importText = text
                } else {
                    fileError = "That file isn't a text private key."
                }
            case .failure(let error):
                fileError = error.localizedDescription
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "key")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Key", role: .destructive) {
                if let d = deleting { keys.delete(id: d.id, connections: connections, credentials: credentials) }
                deleting = nil
            }
        } message: {
            Text("Connections and logins using this key will stop using it. Servers that trust it are not changed. This can't be undone.")
        }
    }

    private func usageCount(_ key: SSHKeyItem) -> Int {
        connections.connections.filter { $0.sshKeyID == key.id }.count
            + credentials.credentials.filter { $0.sshKeyID == key.id }.count
    }
}

private struct KeyRow: View {
    let key: SSHKeyItem
    let usage: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.viewfinder")
                .foregroundStyle(Theme.accent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(key.name).font(.body.weight(.medium))
                Text("\(key.typeDisplay) · \(key.origin == .generated ? "generated" : "imported") · used by \(usage)")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                Text(key.fingerprint)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
    }
}
