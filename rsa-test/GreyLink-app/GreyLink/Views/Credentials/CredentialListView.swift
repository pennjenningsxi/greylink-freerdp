// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct CredentialListView: View {
    @EnvironmentObject private var credentials: CredentialStore
    @EnvironmentObject private var connections: ConnectionStore
    @State private var editing: Credential?
    @State private var creating = false
    @State private var deleting: Credential?
    @State private var confirmDeleteUnused = false
    @EnvironmentObject private var cloud: CloudSync

    /// Logins that no saved connection points at.
    private var unused: [Credential] {
        let referenced = Set(connections.connections.compactMap(\.credentialID))
        return credentials.sorted.filter { !referenced.contains($0.id) }
    }

    var body: some View {
        List {
            if credentials.credentials.isEmpty {
                ContentUnavailableView {
                    Label("No saved logins", systemImage: "person.badge.key")
                } description: {
                    Text("Save a username with a password or SSH key, then pick it in any connection.")
                } actions: {
                    Button("New Login") { creating = true }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(credentials.sorted) { credential in
                        Button {
                            editing = credential
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: credential.method.systemImage)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(credential.displayTitle).font(.body.weight(.medium))
                                        if usageCount(of: credential) == 0 {
                                            Text("UNUSED")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(Theme.secondaryText)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Theme.surfaceRaised, in: Capsule())
                                        }
                                    }
                                    Text("\(credential.username) · \(credential.method.displayName) · used by \(usage(of: credential))")
                                        .font(.caption)
                                        .foregroundStyle(Theme.secondaryText)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button(role: .destructive) { deleting = credential } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } footer: {
                    Text(cloud.enabled
                         ? "Secrets are kept in the iOS Keychain, readable only while the device is unlocked, and sync to your other devices through end-to-end encrypted iCloud Keychain."
                         : "Secrets are kept in the iOS Keychain, readable only while this device is unlocked, and stay on this device.")
                }

                if !unused.isEmpty {
                    Section {
                        Button(role: .destructive) { confirmDeleteUnused = true } label: {
                            Label(unused.count == 1 ? "Delete 1 Unused Login…" : "Delete \(unused.count) Unused Logins…",
                                  systemImage: "trash")
                        }
                    } footer: {
                        Text("Unused logins aren't selected in any saved connection.")
                    }
                }
            }
        }
        .navigationTitle("Logins")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Label("New Login", systemImage: "plus") }
            }
        }
        .sheet(item: $editing) { credential in
            CredentialEditorView(credential: credential)
        }
        .sheet(isPresented: $creating) {
            CredentialEditorView(credential: nil)
        }
        .confirmationDialog("Delete \(deleting?.displayTitle ?? "login")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let d = deleting {
                    connections.detachCredential(d.id)
                    credentials.delete(id: d.id)
                }
                deleting = nil
            }
        } message: {
            Text("Connections using this login will ask for credentials next time.")
        }
        .confirmationDialog(unused.count == 1 ? "Delete 1 unused login?" : "Delete \(unused.count) unused logins?",
                            isPresented: $confirmDeleteUnused, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                for c in unused { credentials.delete(id: c.id) }
            }
        } message: {
            Text(unusedMessage)
        }
    }

    private var unusedMessage: String {
        let names = unused.map(\.displayTitle)
        var text = names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "")
        text += ".\n\nNo saved connection uses these. Their passwords are deleted too"
        text += cloud.enabled ? ", here and on your other synced devices." : "."
        return text
    }

    private func usageCount(of credential: Credential) -> Int {
        connections.connections.filter { $0.credentialID == credential.id }.count
    }

    private func usage(of credential: Credential) -> String {
        let n = usageCount(of: credential)
        return n == 1 ? "1 connection" : "\(n) connections"
    }
}
