// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// Installs a library key's public key on a server (like `ssh-copy-id`):
/// signs in with the connection's password and appends the key to
/// ~/.ssh/authorized_keys if it isn't already there.
@MainActor
final class KeyInstallModel: SSHSessionModel {
    enum Outcome: Equatable {
        case added
        case alreadyPresent
        case failed(String)
    }

    let keyItem: SSHKeyItem
    @Published var outcome: Outcome?

    init(key: SSHKeyItem, connection: Connection, credentials: CredentialStore,
         knownHosts: KnownHostsStore, connections: ConnectionStore) {
        self.keyItem = key
        super.init(connection: connection, credentials: credentials, knownHosts: knownHosts, connections: connections)
    }

    // The key isn't on the server yet, so sign in with a password, and don't
    // replace the profile's login with whatever is typed here.
    override var allowsKeyAuth: Bool { false }
    override var allowsSavingLogin: Bool { false }

    override func didAuthenticate(_ client: SSHConnection) async throws {
        let line = ShellQuote.quote(keyItem.publicKeyLine)
        let command = """
        umask 077; mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && \
        chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys && \
        if grep -qxF \(line) ~/.ssh/authorized_keys; then echo GREYLINK_PRESENT; \
        else printf '%s\\n' \(line) >> ~/.ssh/authorized_keys && echo GREYLINK_ADDED; fi
        """
        logger?.logEvent("Installing public key “\(keyItem.name)” (\(keyItem.fingerprint)) in ~/.ssh/authorized_keys")
        let result = try await client.run(command)
        if result.output.contains("GREYLINK_ADDED") {
            outcome = .added
            logger?.logEvent("Public key added")
        } else if result.output.contains("GREYLINK_PRESENT") {
            outcome = .alreadyPresent
            logger?.logEvent("Public key was already installed")
        } else {
            let message = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = message.isEmpty ? "The server did not confirm the change." : message
            outcome = .failed(reason)
            logger?.logEvent("Key install failed: \(reason)")
        }
    }
}
