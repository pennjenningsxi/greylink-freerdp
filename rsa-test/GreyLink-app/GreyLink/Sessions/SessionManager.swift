// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// One open session of any protocol.
enum ActiveSession: Identifiable {
    case terminal(TerminalSessionModel)
    case scp(SCPSessionModel)
    case rdp(RDPSessionModel)

    var id: UUID {
        switch self {
        case .terminal(let m): return m.id
        case .scp(let m): return m.id
        case .rdp(let m): return m.id
        }
    }

    @MainActor var connection: Connection {
        switch self {
        case .terminal(let m): return m.connection
        case .scp(let m): return m.connection
        case .rdp(let m): return m.connection
        }
    }

    @MainActor var status: SessionStatus {
        switch self {
        case .terminal(let m): return m.status
        case .scp(let m): return m.status
        case .rdp(let m): return m.status
        }
    }
}

/// Keeps every open session alive so the user can switch between them
/// (sidebar on iPad and the unfolded iPhone Duo, a list on the folded phone).
@MainActor
final class SessionManager: ObservableObject {
    @Published private(set) var sessions: [ActiveSession] = []

    let connections: ConnectionStore
    let credentials: CredentialStore
    let knownHosts: KnownHostsStore

    init(connections: ConnectionStore, credentials: CredentialStore, knownHosts: KnownHostsStore) {
        self.connections = connections
        self.credentials = credentials
        self.knownHosts = knownHosts
    }

    func session(id: UUID) -> ActiveSession? {
        sessions.first { $0.id == id }
    }

    /// Opens a new session for a saved connection and starts it.
    @discardableResult
    func open(_ connection: Connection) -> ActiveSession {
        let session: ActiveSession
        switch connection.kind {
        case .ssh:
            let model = TerminalSessionModel(connection: connection, credentials: credentials, knownHosts: knownHosts, connections: connections)
            session = .terminal(model)
            model.start()
        case .scp:
            let model = SCPSessionModel(connection: connection, credentials: credentials, knownHosts: knownHosts, connections: connections)
            session = .scp(model)
            model.start()
        case .rdp:
            let model = RDPSessionModel(connection: connection, credentials: credentials, connections: connections)
            session = .rdp(model)
        }
        sessions.append(session)
        return session
    }

    func close(id: UUID) {
        guard let session = session(id: id) else { return }
        switch session {
        case .terminal(let m): m.disconnect()
        case .scp(let m): m.disconnect()
        case .rdp(let m): m.end()
        }
        sessions.removeAll { $0.id == id }
    }

    /// Reorders tabs: the dragged session takes the place of the tab it was dropped on.
    func move(id: UUID, onto target: UUID) {
        guard id != target, let from = sessions.firstIndex(where: { $0.id == id }),
              let to = sessions.firstIndex(where: { $0.id == target }) else { return }
        let item = sessions.remove(at: from)
        sessions.insert(item, at: to)
    }

    func closeAll() {
        for s in sessions { close(id: s.id) }
    }
}
