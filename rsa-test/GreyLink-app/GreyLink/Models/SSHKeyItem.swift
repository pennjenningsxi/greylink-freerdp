// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// A key in the SSH key library. The private key lives only in the Keychain.
struct SSHKeyItem: Identifiable, Codable, Hashable {
    enum Origin: String, Codable {
        case generated
        case imported
    }

    var id: UUID = UUID()
    var name: String
    /// OpenSSH public key line: "ssh-ed25519 AAAA… comment".
    var publicKeyLine: String
    var origin: Origin
    var createdAt: Date = Date()

    /// OpenSSH type string, e.g. "ssh-ed25519".
    var openSSHType: String { String(publicKeyLine.split(separator: " ").first ?? "") }

    var typeDisplay: String {
        if let bits = SSHKeys.rsaBits(publicKeyLine: publicKeyLine) { return "RSA \(bits)" }
        return SSHKeyType.displayName(forOpenSSHType: openSSHType)
    }

    var fingerprint: String { KnownHostsStore.fingerprint(of: publicKeyLine) }
}
