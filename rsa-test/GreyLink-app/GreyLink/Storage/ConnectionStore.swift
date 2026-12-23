// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// Saved connection profiles. With iCloud sync on, they also sync through iCloud Keychain.
@MainActor
final class ConnectionStore: ObservableObject {
    @Published private(set) var connections: [Connection] = []

    private let file = JSONFileStore<[Connection]>(filename: "connections.json")
    private let cloud = CloudMirror<Connection>(kind: "connection")

    init() {
        connections = file.load() ?? []
    }

    var sorted: [Connection] {
        connections.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func connection(id: UUID) -> Connection? {
        connections.first { $0.id == id }
    }

    func upsert(_ connection: Connection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        persist()
    }

    func rename(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[index].name = trimmed
        persist()
    }

    @discardableResult
    func duplicate(id: UUID) -> Connection? {
        guard var copy = connection(id: id) else { return nil }
        copy.id = UUID()
        copy.name = uniqueName(base: copy.name + " copy")
        copy.createdAt = Date()
        copy.lastConnectedAt = nil
        connections.append(copy)
        persist()
        return copy
    }

    func toggleFavorite(id: UUID) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[index].isFavorite.toggle()
        persist()
    }

    func markConnected(id: UUID) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[index].lastConnectedAt = Date()
        persist()
    }

    func delete(ids: Set<UUID>) {
        connections.removeAll { ids.contains($0.id) }
        persist()
    }

    /// Called when a credential is deleted so profiles fall back to "ask every time".
    func detachCredential(_ credentialID: UUID) {
        var changed = false
        for index in connections.indices where connections[index].credentialID == credentialID {
            connections[index].credentialID = nil
            changed = true
        }
        if changed { persist() }
    }

    /// Called when an SSH key is deleted.
    func detachKey(_ keyID: UUID) {
        var changed = false
        for index in connections.indices where connections[index].sshKeyID == keyID {
            connections[index].sshKeyID = nil
            changed = true
        }
        if changed { persist() }
    }

    /// Sets (or clears) the SSH key a profile signs in with.
    func setKey(_ keyID: UUID?, for connectionID: UUID) {
        guard let index = connections.firstIndex(where: { $0.id == connectionID }) else { return }
        connections[index].sshKeyID = keyID
        persist()
    }

    func uniqueName(base: String) -> String {
        let names = Set(connections.map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private func persist() {
        file.save(connections)
        cloud.push(Dictionary(uniqueKeysWithValues: connections.map { ($0.id, $0) }))
    }

    // MARK: iCloud sync

    func cloudSync() -> CloudSyncResult {
        guard let pull = cloud.pull() else { return .unavailable }
        let local = Dictionary(uniqueKeysWithValues: connections.map { ($0.id, $0) })
        let merged = CloudMirror<Connection>.merge(local: local, pull: pull)
        let updated = orderedMerge(connections, merged)
        if updated != connections {
            connections = updated
            file.save(connections)
        }
        if let error = cloud.push(merged) { return .failed(error) }
        return .synced
    }

    func cloudReset() { cloud.reset() }
}
