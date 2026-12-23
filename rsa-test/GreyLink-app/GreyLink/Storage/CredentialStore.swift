// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// Saved logins. Metadata is kept in a JSON file; secrets go to the device-only Keychain.
/// With iCloud sync on, each login (metadata and secret together) is also stored in iCloud Keychain.
@MainActor
final class CredentialStore: ObservableObject {
    @Published private(set) var credentials: [Credential] = []

    private let file = JSONFileStore<[Credential]>(filename: "credentials.json")
    private let cloud = CloudMirror<SyncedCredential>(kind: "credential")

    init() {
        credentials = file.load() ?? []
    }

    var sorted: [Credential] {
        credentials.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    func credential(id: UUID?) -> Credential? {
        guard let id else { return nil }
        return credentials.first { $0.id == id }
    }

    func save(_ credential: Credential, secret: CredentialSecret) throws {
        let data = try JSONEncoder().encode(secret)
        try KeychainService.set(data, account: credential.id.uuidString)
        if let index = credentials.firstIndex(where: { $0.id == credential.id }) {
            credentials[index] = credential
        } else {
            credentials.append(credential)
        }
        persist()
    }

    func secret(for credentialID: UUID) -> CredentialSecret? {
        guard let data = try? KeychainService.get(account: credentialID.uuidString) else { return nil }
        return try? JSONDecoder().decode(CredentialSecret.self, from: data)
    }

    /// Called when an SSH key is deleted: key logins that used it will ask again.
    func detachKey(_ keyID: UUID) {
        var changed = false
        for index in credentials.indices where credentials[index].sshKeyID == keyID {
            credentials[index].sshKeyID = nil
            credentials[index].publicKeyLine = nil
            changed = true
        }
        if changed { persist() }
    }

    func delete(id: UUID) {
        KeychainService.delete(account: id.uuidString)
        credentials.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        file.save(credentials)
        cloud.push(cloudRecords())
    }

    // MARK: iCloud sync

    private func cloudRecords() -> [UUID: SyncedCredential] {
        var out: [UUID: SyncedCredential] = [:]
        for c in credentials {
            out[c.id] = SyncedCredential(credential: c, secret: secret(for: c.id) ?? CredentialSecret())
        }
        return out
    }

    func cloudSync() -> CloudSyncResult {
        guard let pull = cloud.pull() else { return .unavailable }
        let local = cloudRecords()
        let merged = CloudMirror<SyncedCredential>.merge(local: local, pull: pull)
        // Secrets: write changed ones to this device's keychain, delete removed ones.
        for (id, record) in merged where local[id]?.secret != record.secret {
            if let data = try? JSONEncoder().encode(record.secret) {
                try? KeychainService.set(data, account: id.uuidString)
            }
        }
        for id in local.keys where merged[id] == nil {
            KeychainService.delete(account: id.uuidString)
        }
        let updated = orderedMerge(credentials, merged.mapValues(\.credential))
        if updated != credentials {
            credentials = updated
            file.save(credentials)
        }
        if let error = cloud.push(merged) { return .failed(error) }
        return .synced
    }

    func cloudReset() { cloud.reset() }
}

/// A login as stored in iCloud Keychain: its details and its secret in one encrypted item.
struct SyncedCredential: Codable {
    var credential: Credential
    var secret: CredentialSecret
}
