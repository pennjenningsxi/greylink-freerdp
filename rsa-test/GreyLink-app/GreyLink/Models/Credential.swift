// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

enum CredentialAuthMethod: String, Codable, CaseIterable, Identifiable {
    case password
    case privateKey

    var id: String { rawValue }
    var displayName: String { self == .password ? "Password" : "SSH Key" }
    var systemImage: String { self == .password ? "key.horizontal" : "key.viewfinder" }
}

/// Non-secret metadata about a saved login. Stored as JSON.
/// The secret itself (password / private key) lives only in the Keychain.
struct Credential: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var label: String
    var username: String
    var method: CredentialAuthMethod
    /// For key logins: the key in the SSH key library to sign in with.
    var sshKeyID: UUID?
    /// For key credentials: the OpenSSH public key line, so it can be copied again later.
    var publicKeyLine: String?
    var createdAt: Date = Date()

    var displayTitle: String {
        label.isEmpty ? username : label
    }
}

/// Secret material stored in the Keychain, keyed by `Credential.id`.
/// `privateKey` is only used by logins saved before the SSH key library existed;
/// they are migrated into the library at launch.
struct CredentialSecret: Codable, Equatable {
    var password: String?
    var privateKey: String?
}
