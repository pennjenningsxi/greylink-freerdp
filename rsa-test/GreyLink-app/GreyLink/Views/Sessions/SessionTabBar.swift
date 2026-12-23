// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// Tabs across the top for every open session. All sessions keep running in the background;
/// a tab just chooses which one is on screen.
struct SessionTabBar: View {
    @EnvironmentObject private var sessions: SessionManager
    @EnvironmentObject private var connections: ConnectionStore
    @Binding var selection: SidebarItem?

    @State private var confirmingClose: ActiveSession?

    private var selectedID: UUID? {
        if case .session(let id) = selection { return id }
        return nil
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(sessions.sessions) { session in
                            SessionTab(session: session,
                                       isSelected: session.id == selectedID,
                                       onSelect: { select(session.id) },
                                       onClose: { requestClose(session) })
                                .id(session.id)
                                .contextMenu { tabMenu(session) }
                                .draggable(session.id.uuidString)
                                .dropDestination(for: String.self) { items, _ in
                                    guard let first = items.first, let moved = UUID(uuidString: first) else { return false }
                                    withAnimation(.snappy) { sessions.move(id: moved, onto: session.id) }
                                    return true
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .onChange(of: selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            newSessionMenu
                .padding(.trailing, 8)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 0.5) }
        .background(shortcuts)
        .confirmationDialog(closeTitle, isPresented: Binding(get: { confirmingClose != nil },
                                                             set: { if !$0 { confirmingClose = nil } }),
                            titleVisibility: .visible) {
            Button("Disconnect and Close", role: .destructive) {
                if let s = confirmingClose { close(s) }
                confirmingClose = nil
            }
        } message: {
            Text("The session is still connected.")
        }
    }

    // MARK: Pieces

    private var newSessionMenu: some View {
        Menu {
            let favorites = connections.sorted.filter(\.isFavorite)
            let others = connections.sorted.filter { !$0.isFavorite }
            if connections.connections.isEmpty {
                Text("No saved connections")
            }
            if !favorites.isEmpty {
                Section("Favorites") { ForEach(favorites) { connectionButton($0) } }
            }
            if !others.isEmpty {
                Section("Connections") { ForEach(others) { connectionButton($0) } }
            }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .frame(width: 34, height: 34)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 9))
        }
        .accessibilityLabel("New Session")
    }

    private func connectionButton(_ c: Connection) -> some View {
        Button { open(c) } label: { Label(c.name, systemImage: c.kind.systemImage) }
    }

    @ViewBuilder
    private func tabMenu(_ session: ActiveSession) -> some View {
        Button { open(session.connection) } label: {
            Label("New Session to \(session.connection.name)", systemImage: "plus.square.on.square")
        }
        Button { selection = .connection(session.connection.id) } label: {
            Label("Show Connection", systemImage: "info.circle")
        }
        Divider()
        if sessions.sessions.count > 1 {
            Button(role: .destructive) { closeOthers(keeping: session) } label: {
                Label("Close Other Tabs", systemImage: "xmark.square")
            }
        }
        Button(role: .destructive) { close(session) } label: {
            Label("Close Tab", systemImage: "xmark")
        }
    }

    /// Hardware-keyboard shortcuts: ⌘⇧] next tab, ⌘⇧[ previous tab (as in Safari).
    private var shortcuts: some View {
        ZStack {
            Button("Next Tab") { step(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { step(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private var closeTitle: String {
        "Close \(confirmingClose?.connection.name ?? "session")?"
    }

    // MARK: Actions

    private func select(_ id: UUID) {
        selection = .session(id)
    }

    private func open(_ connection: Connection) {
        let s = sessions.open(connection)
        selection = .session(s.id)
    }

    private func step(_ delta: Int) {
        let all = sessions.sessions
        guard !all.isEmpty else { return }
        let current = all.firstIndex { $0.id == selectedID } ?? (delta > 0 ? -1 : 0)
        let next = (current + delta + all.count) % all.count
        select(all[next].id)
    }

    private func requestClose(_ session: ActiveSession) {
        if session.status.isLive { confirmingClose = session } else { close(session) }
    }

    /// Closing the visible tab shows its neighbour (or the connection page if it was the last tab).
    private func close(_ session: ActiveSession) {
        if session.id == selectedID {
            let all = sessions.sessions
            if let i = all.firstIndex(where: { $0.id == session.id }) {
                let neighbour = all.indices.contains(i + 1) ? all[i + 1] : (i > 0 ? all[i - 1] : nil)
                selection = neighbour.map { .session($0.id) } ?? .connection(session.connection.id)
            }
        }
        sessions.close(id: session.id)
    }

    private func closeOthers(keeping session: ActiveSession) {
        for s in sessions.sessions where s.id != session.id { sessions.close(id: s.id) }
        selection = .session(session.id)
    }
}

/// One tab: protocol icon with a status dot, the connection name, and a close button.
private struct SessionTab: View {
    let session: ActiveSession
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        switch session {
        case .terminal(let m): SSHTab(model: m, isSelected: isSelected, onSelect: onSelect, onClose: onClose)
        case .scp(let m): SSHTab(model: m, isSelected: isSelected, onSelect: onSelect, onClose: onClose)
        case .rdp(let m): RDPTab(model: m, isSelected: isSelected, onSelect: onSelect, onClose: onClose)
        }
    }
}

private struct SSHTab: View {
    @ObservedObject var model: SSHSessionModel
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    var body: some View {
        TabLabel(connection: model.connection, status: model.status, isLogging: model.isLogging,
                 isSelected: isSelected, onSelect: onSelect, onClose: onClose)
    }
}

private struct RDPTab: View {
    @ObservedObject var model: RDPSessionModel
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    var body: some View {
        TabLabel(connection: model.connection, status: model.status, isLogging: model.isLogging,
                 isSelected: isSelected, onSelect: onSelect, onClose: onClose)
    }
}

private struct TabLabel: View {
    let connection: Connection
    let status: SessionStatus
    let isLogging: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: connection.kind.systemImage)
                    .font(.subheadline)
                    .foregroundStyle(Theme.tint(for: connection.kind))
                    .frame(width: 20, height: 20)
                Circle()
                    .fill(Theme.statusColor(status))
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                    .offset(x: 3, y: 3)
            }
            Text(connection.name)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.white : Theme.secondaryText)
            if isLogging {
                Circle().fill(Color.red).frame(width: 6, height: 6).accessibilityLabel("Logging")
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close \(connection.name)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(minWidth: 110, maxWidth: 220, minHeight: 34)
        .background(isSelected ? Theme.surfaceRaised : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isSelected ? Theme.stroke : Color.clear))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onTapGesture(perform: onSelect)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(status.label)
        .hoverEffect(.highlight)
    }
}
