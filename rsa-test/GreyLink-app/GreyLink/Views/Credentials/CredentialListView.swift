import SwiftUI

struct CredentialListView: View {
    @EnvironmentObject private var credentials: CredentialStore
    @EnvironmentObject private var connections: ConnectionStore
    @State private var editing: Credential?
    @State private var creating = false
    @State private var deleting: Credential?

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
                                    Text(credential.displayTitle).font(.body.weight(.medium))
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
                    Text("Secrets are kept in the iOS Keychain, readable only while this device is unlocked, and never synced.")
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
    }

    private func usage(of credential: Credential) -> String {
        let n = connections.connections.filter { $0.credentialID == credential.id }.count
        return n == 1 ? "1 connection" : "\(n) connections"
    }
}
