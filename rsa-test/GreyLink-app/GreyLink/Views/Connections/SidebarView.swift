// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var credentials: CredentialStore
    @EnvironmentObject private var sessions: SessionManager
    @EnvironmentObject private var keys: SSHKeyStore
    @Binding var selection: SidebarItem?
    @Binding var showNewConnection: Bool

    @State private var search = ""
    @State private var editing: Connection?
    @State private var renaming: Connection?
    @State private var deleting: Connection?

    private var filtered: [Connection] {
        let all = connections.sorted
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.host.localizedCaseInsensitiveContains(q)
                || $0.kind.displayName.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                BrandHeader()
                    .listRowBackground(Color.clear)
            }

            if !sessions.sessions.isEmpty {
                Section("Active Sessions") {
                    ForEach(sessions.sessions) { session in
                        SessionRow(session: session)
                            .tag(SidebarItem.session(session.id))
                            .swipeActions {
                                Button(role: .destructive) {
                                    close(session)
                                } label: { Label("Close", systemImage: "xmark") }
                            }
                            .contextMenu {
                                Button(role: .destructive) { close(session) } label: {
                                    Label("Close Session", systemImage: "xmark.circle")
                                }
                            }
                    }
                }
            }

            let favorites = filtered.filter(\.isFavorite)
            if !favorites.isEmpty {
                Section("Favorites") {
                    ForEach(favorites) { connectionRow($0) }
                }
            }

            Section("Connections") {
                if connections.connections.isEmpty {
                    Button {
                        showNewConnection = true
                    } label: {
                        Label("Add your first connection", systemImage: "plus.circle")
                    }
                } else if filtered.isEmpty {
                    Text("No matches").foregroundStyle(Theme.secondaryText)
                } else {
                    ForEach(filtered.filter { !$0.isFavorite }) { connectionRow($0) }
                }
            }

            Section("Library") {
                Label("Logins", systemImage: "person.badge.key")
                    .tag(SidebarItem.credentials)
                Label("SSH Keys", systemImage: "key.viewfinder")
                    .tag(SidebarItem.sshKeys)
                Label("Session Logs", systemImage: "doc.text.magnifyingglass")
                    .tag(SidebarItem.logs)
                Label("Settings", systemImage: "gearshape")
                    .tag(SidebarItem.settings)
                Label("About GreyLink", systemImage: "info.circle")
                    .tag(SidebarItem.about)
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $search, prompt: "Search connections")
        .navigationTitle(AppInfo.name)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { selection = .about } label: {
                    Label("About GreyLink", systemImage: "info.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showNewConnection = true
                } label: {
                    Label("New Connection", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .sheet(item: $editing) { connection in
            ConnectionEditorView(connection: connection)
        }
        .renameConnection($renaming)
        .confirmationDialog("Delete \(deleting?.name ?? "connection")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let d = deleting {
                    connections.delete(ids: [d.id])
                    if selection == .connection(d.id) { selection = nil }
                }
                deleting = nil
            }
        } message: {
            Text("The saved login is kept. Existing log files are not affected.")
        }
    }

    @ViewBuilder
    private func connectionRow(_ connection: Connection) -> some View {
        ConnectionRow(connection: connection, credential: credentials.credential(id: connection.credentialID))
            .tag(SidebarItem.connection(connection.id))
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { deleting = connection } label: { Label("Delete", systemImage: "trash") }
                Button { renaming = connection } label: { Label("Rename", systemImage: "pencil") }
                    .tint(.gray)
            }
            .swipeActions(edge: .leading) {
                Button { connect(connection) } label: { Label("Connect", systemImage: "bolt.fill") }
                    .tint(.green)
            }
            .contextMenu {
                Button { connect(connection) } label: { Label("Connect", systemImage: "bolt.fill") }
                Divider()
                Button { renaming = connection } label: { Label("Rename", systemImage: "pencil") }
                Button { editing = connection } label: { Label("Edit", systemImage: "slider.horizontal.3") }
                Button { connections.duplicate(id: connection.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                if connection.kind != .rdp {
                    Menu {
                        Picker("SSH Key", selection: Binding(
                            get: { connection.sshKeyID },
                            set: { connections.setKey($0, for: connection.id) })) {
                            Text("None").tag(UUID?.none)
                            ForEach(keys.sorted) { key in
                                Text(key.name).tag(UUID?.some(key.id))
                            }
                        }
                        if let key = keys.key(id: connection.sshKeyID) {
                            Button { copyPublicKey(key) } label: { Label("Copy Public Key", systemImage: "doc.on.doc") }
                        }
                    } label: {
                        Label("SSH Key", systemImage: "key.viewfinder")
                    }
                }
                Button { connections.toggleFavorite(id: connection.id) } label: {
                    Label(connection.isFavorite ? "Remove Favorite" : "Favorite",
                          systemImage: connection.isFavorite ? "star.slash" : "star")
                }
                Divider()
                Button(role: .destructive) { deleting = connection } label: { Label("Delete", systemImage: "trash") }
            }
    }

    private func connect(_ connection: Connection) {
        let session = sessions.open(connection)
        selection = .session(session.id)
    }

    private func close(_ session: ActiveSession) {
        let connectionID = session.connection.id
        if selection == .session(session.id) { selection = .connection(connectionID) }
        sessions.close(id: session.id)
    }
}

struct ConnectionRow: View {
    let connection: Connection
    let credential: Credential?

    var body: some View {
        HStack(spacing: 12) {
            ProtocolIcon(kind: connection.kind)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(connection.name).font(.body.weight(.medium)).lineLimit(1)
                    if connection.isFavorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            ProtocolBadge(kind: connection.kind)
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        if let user = credential?.username, !user.isEmpty {
            return "\(user)@\(connection.addressDescription)"
        }
        return connection.addressDescription
    }
}

struct SessionRow: View {
    let session: ActiveSession

    var body: some View {
        switch session {
        case .terminal(let model): SSHSessionRow(model: model)
        case .scp(let model): SSHSessionRow(model: model)
        case .rdp(let model): RDPSessionRow(model: model)
        }
    }
}

private struct SSHSessionRow: View {
    @ObservedObject var model: SSHSessionModel
    var body: some View {
        SessionRowContent(connection: model.connection, status: model.status, isLogging: model.isLogging, since: model.startedAt)
    }
}

private struct RDPSessionRow: View {
    @ObservedObject var model: RDPSessionModel
    var body: some View {
        SessionRowContent(connection: model.connection, status: model.status, isLogging: model.isLogging, since: model.startedAt)
    }
}

private struct SessionRowContent: View {
    let connection: Connection
    let status: SessionStatus
    let isLogging: Bool
    let since: Date

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                ProtocolIcon(kind: connection.kind)
                Circle()
                    .fill(Theme.statusColor(status))
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.black, lineWidth: 2))
                    .offset(x: 3, y: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.name).font(.body.weight(.medium)).lineLimit(1)
                Text("\(status.label) · \(since, style: .relative)")
                    .font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            if isLogging { RecordingBadge() }
        }
    }
}

// MARK: - Rename

private struct RenameConnectionModifier: ViewModifier {
    @EnvironmentObject private var connections: ConnectionStore
    @Binding var target: Connection?
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert("Rename Connection",
                   isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                TextField("Name", text: $text)
                    .textInputAutocapitalization(.words)
                Button("Save") {
                    if let t = target { connections.rename(id: t.id, to: text) }
                    target = nil
                }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) { target = nil }
            } message: {
                Text("New session logs will use this name.")
            }
            .onChange(of: target) { _, newValue in
                text = newValue?.name ?? ""
            }
    }
}

extension View {
    /// Presents a rename prompt whenever `target` is set.
    func renameConnection(_ target: Binding<Connection?>) -> some View {
        modifier(RenameConnectionModifier(target: target))
    }
}
