// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct ConnectionDetailView: View {
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var credentials: CredentialStore
    @EnvironmentObject private var sessions: SessionManager
    @EnvironmentObject private var keys: SSHKeyStore
    let connectionID: UUID
    @Binding var selection: SidebarItem?

    @State private var editing = false
    @State private var renaming: Connection?
    @State private var confirmDelete = false

    var body: some View {
        if let connection = connections.connection(id: connectionID) {
            content(connection)
        } else {
            ContentUnavailableView("Connection deleted", systemImage: "trash")
        }
    }

    private func content(_ connection: Connection) -> some View {
        let credential = credentials.credential(id: connection.credentialID)
        let key = connection.kind == .rdp ? nil
            : keys.key(id: connection.sshKeyID ?? (credential?.method == .privateKey ? credential?.sshKeyID : nil))
        let openSessions = sessions.sessions.filter { $0.connection.id == connection.id }

        return ScrollView {
            VStack(spacing: 20) {
                // Header
                VStack(spacing: 12) {
                    ProtocolIcon(kind: connection.kind, size: 72)
                    Text(connection.name)
                        .font(.title.weight(.semibold))
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        ProtocolBadge(kind: connection.kind)
                        Text(connection.kind.longName).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                }
                .padding(.top, 24)

                Button {
                    let s = sessions.open(connection)
                    selection = .session(s.id)
                } label: {
                    Label("Connect", systemImage: "bolt.fill")
                        .font(.headline)
                        .frame(maxWidth: 360)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .keyboardShortcut(.return, modifiers: .command)

                // Details
                Panel {
                    VStack(alignment: .leading, spacing: 14) {
                        DetailRow(title: "Host", value: connection.host, icon: "server.rack")
                        DetailRow(title: "Port", value: String(connection.port), icon: "number")
                        DetailRow(title: "Login",
                                  value: credential.map { "\($0.displayTitle) (\($0.method.displayName))" } ?? "Ask each time",
                                  icon: "person.badge.key")
                        if connection.kind != .rdp {
                            DetailRow(title: "SSH Key",
                                      value: key.map { "\($0.name) · \($0.typeDisplay)" } ?? "None",
                                      icon: "key.viewfinder")
                        }
                        if connection.kind == .scp {
                            DetailRow(title: "Remote folder", value: connection.scpRemoteDirectory, icon: "folder")
                        }
                        if connection.kind == .rdp {
                            if !connection.rdp.domain.isEmpty {
                                DetailRow(title: "Domain", value: connection.rdp.domain, icon: "building.2")
                            }
                            if !connection.rdp.gateway.isEmpty {
                                DetailRow(title: "Gateway", value: connection.rdp.gateway, icon: "arrow.triangle.branch")
                            }
                            DetailRow(title: "Resolution", value: connection.rdp.resolution.displayName + (connection.rdp.adminSession ? " · admin session" : ""), icon: "rectangle.inset.filled")
                        }
                        if let last = connection.lastConnectedAt {
                            DetailRow(title: "Last connected", value: last.formatted(date: .abbreviated, time: .shortened), icon: "clock")
                        }
                        if !connection.notes.isEmpty {
                            DetailRow(title: "Notes", value: connection.notes, icon: "note.text")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !openSessions.isEmpty {
                    Panel {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Open sessions").font(.headline)
                            ForEach(openSessions) { session in
                                Button {
                                    selection = .session(session.id)
                                } label: {
                                    SessionRow(session: session)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationTitle(connection.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { connections.toggleFavorite(id: connection.id) } label: {
                    Label("Favorite", systemImage: connection.isFavorite ? "star.fill" : "star")
                }
                Menu {
                    Button { editing = true } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                    if let key {
                        Button { copyPublicKey(key) } label: { Label("Copy Public Key", systemImage: "doc.on.doc") }
                        ShareLink(item: key.publicKeyLine) { Label("Share Public Key", systemImage: "square.and.arrow.up") }
                    }
                    Button { renaming = connection } label: { Label("Rename", systemImage: "pencil") }
                    Button {
                        if let copy = connections.duplicate(id: connection.id) { selection = .connection(copy.id) }
                    } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $editing) {
            ConnectionEditorView(connection: connection)
        }
        .renameConnection($renaming)
        .confirmationDialog("Delete \(connection.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                connections.delete(ids: [connection.id])
                selection = nil
            }
        }
    }
}

private struct DetailRow: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(Theme.secondaryText)
                Text(value).font(.body).textSelection(.enabled)
            }
        }
    }
}
