import Foundation

/// Saved logins. Metadata is kept in a JSON file; secrets go to the Keychain.
@MainActor
final class CredentialStore: ObservableObject {
    @Published private(set) var credentials: [Credential] = []

    private let file = JSONFileStore<[Credential]>(filename: "credentials.json")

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
        file.save(credentials)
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
        if changed { file.save(credentials) }
    }

    func delete(id: UUID) {
        KeychainService.delete(account: id.uuidString)
        credentials.removeAll { $0.id == id }
        file.save(credentials)
    }
}
