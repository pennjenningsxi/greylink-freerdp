// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import NIOSSH

/// The SSH key library: generated and imported keys that logins and
/// connection profiles can point at.
@MainActor
final class SSHKeyStore: ObservableObject {
    static let shared = SSHKeyStore()

    @Published private(set) var keys: [SSHKeyItem] = []
    private let file = JSONFileStore<[SSHKeyItem]>(filename: "ssh_keys.json")
    private let cloud = CloudMirror<SyncedKey>(kind: "sshkey")

    init() {
        keys = file.load() ?? []
    }

    var sorted: [SSHKeyItem] {
        keys.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func key(id: UUID?) -> SSHKeyItem? {
        guard let id else { return nil }
        return keys.first { $0.id == id }
    }

    private static func account(_ id: UUID) -> String { "sshkey.\(id.uuidString)" }

    // MARK: - Create

    /// Generates a new key pair and adds it to the library.
    @discardableResult
    func generate(name: String, type: SSHKeyType, comment: String) async throws -> SSHKeyItem {
        // RSA generation takes a few seconds, so it runs off the main thread.
        let generated = try await Task.detached(priority: .userInitiated) {
            try SSHKeys.generate(type: type, comment: comment)
        }.value
        return try store(name: name, privateKeyPEM: generated.privateKeyPEM,
                         publicKeyLine: generated.publicKeyLine, origin: .generated)
    }

    /// Validates a pasted / imported private key and adds it to the library.
    @discardableResult
    func importKey(name: String, privateKeyText: String, comment: String) throws -> SSHKeyItem {
        let text = privateKeyText.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        _ = try SSHKeys.parsePrivateKey(text)
        guard let line = SSHKeys.publicKeyLine(forPrivateKey: text, comment: comment) else {
            throw SSHKeyError.malformed
        }
        if let existing = keys.first(where: { Self.sameKey($0.publicKeyLine, line) }) {
            throw SSHKeyStoreError.duplicate(existing.name)
        }
        return try store(name: name, privateKeyPEM: text, publicKeyLine: line, origin: .imported)
    }

    private func store(name: String, privateKeyPEM: String, publicKeyLine: String, origin: SSHKeyItem.Origin) throws -> SSHKeyItem {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = SSHKeyItem(name: trimmed.isEmpty ? uniqueName("SSH Key") : trimmed,
                              publicKeyLine: publicKeyLine, origin: origin)
        try KeychainService.set(Data(privateKeyPEM.utf8), account: Self.account(item.id))
        keys.append(item)
        persist()
        return item
    }

    // MARK: - Read

    func privateKeyText(id: UUID) -> String? {
        guard let data = try? KeychainService.get(account: Self.account(id)) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func loadPrivateKey(id: UUID) throws -> NIOSSHPrivateKey {
        guard let text = privateKeyText(id: id) else { throw SSHKeyStoreError.missingSecret }
        return try SSHKeys.parsePrivateKey(text)
    }

    // MARK: - Update / delete

    func rename(id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = keys.firstIndex(where: { $0.id == id }) else { return }
        keys[i].name = trimmed
        persist()
    }

    /// Deletes a key and clears every reference to it in profiles and logins.
    func delete(id: UUID, connections: ConnectionStore, credentials: CredentialStore) {
        connections.detachKey(id)
        credentials.detachKey(id)
        KeychainService.delete(account: Self.account(id))
        keys.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        file.save(keys)
        cloud.push(cloudRecords())
    }

    // MARK: - iCloud sync

    private func cloudRecords() -> [UUID: SyncedKey] {
        var out: [UUID: SyncedKey] = [:]
        for k in keys {
            guard let pem = privateKeyText(id: k.id) else { continue }
            out[k.id] = SyncedKey(item: k, privateKey: pem)
        }
        return out
    }

    func cloudSync() -> CloudSyncResult {
        guard let pull = cloud.pull() else { return .unavailable }
        let local = cloudRecords()
        let merged = CloudMirror<SyncedKey>.merge(local: local, pull: pull)
        for (id, record) in merged where local[id]?.privateKey != record.privateKey {
            try? KeychainService.set(Data(record.privateKey.utf8), account: Self.account(id))
        }
        for id in local.keys where merged[id] == nil {
            KeychainService.delete(account: Self.account(id))
        }
        let updated = orderedMerge(keys, merged.mapValues(\.item))
        if updated != keys {
            keys = updated
            file.save(keys)
        }
        if let error = cloud.push(merged) { return .failed(error) }
        return .synced
    }

    func cloudReset() { cloud.reset() }

    func uniqueName(_ base: String) -> String {
        let names = Set(keys.map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private static func sameKey(_ a: String, _ b: String) -> Bool {
        a.split(separator: " ").prefix(2) == b.split(separator: " ").prefix(2)
    }

    // MARK: - Migration

    /// Earlier builds stored the private key inside the login itself.
    /// Move any such keys into the library and point the login at them.
    func migrateLegacyKeys(credentials: CredentialStore) {
        for credential in credentials.credentials where credential.method == .privateKey && credential.sshKeyID == nil {
            guard let pem = credentials.secret(for: credential.id)?.privateKey, !pem.isEmpty else { continue }
            let line = credential.publicKeyLine
                ?? SSHKeys.publicKeyLine(forPrivateKey: pem, comment: "\(credential.username)@GreyLink")
            guard let line else { continue }
            let item: SSHKeyItem
            if let existing = keys.first(where: { Self.sameKey($0.publicKeyLine, line) }) {
                item = existing
            } else if let created = try? store(name: credential.displayTitle, privateKeyPEM: pem,
                                               publicKeyLine: line, origin: .imported) {
                item = created
            } else {
                continue
            }
            var updated = credential
            updated.sshKeyID = item.id
            updated.publicKeyLine = item.publicKeyLine
            try? credentials.save(updated, secret: CredentialSecret())
        }
    }
}

enum SSHKeyStoreError: LocalizedError {
    case missingSecret
    case duplicate(String)

    var errorDescription: String? {
        switch self {
        case .missingSecret: return "The private key for this SSH key is missing from the Keychain."
        case .duplicate(let name): return "This key is already in your library as “\(name)”."
        }
    }
}

/// An SSH key as stored in iCloud Keychain: its details and private key in one encrypted item.
struct SyncedKey: Codable {
    var item: SSHKeyItem
    var privateKey: String
}
