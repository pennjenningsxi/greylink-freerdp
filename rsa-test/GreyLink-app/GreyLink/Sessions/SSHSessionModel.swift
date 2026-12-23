// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import NIOSSH

enum SessionStatus: Equatable {
    case idle
    case needsCredentials
    case connecting
    case connected
    case disconnected(String?)
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "Ready"
        case .needsCredentials: return "Login required"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .disconnected: return "Disconnected"
        case .failed: return "Failed"
        }
    }

    var isLive: Bool { self == .connected || self == .connecting }
}

enum LoginPromptKind: Equatable {
    /// Ask for username and password (username may be pre-filled from the login).
    case password(prefill: String?)
    /// An SSH key is chosen but no username is known: ask for the username only.
    case keyUsername(keyName: String)
}

/// A pending "do you trust this host key?" question.
struct HostKeyPrompt: Identifiable {
    let id = UUID()
    let endpoint: String
    let keyType: String
    let fingerprint: String
    let previousFingerprint: String?
    /// Shown for RSA host keys: severe for SHA-1 (ssh-rsa) or short keys, informational otherwise.
    var securityNote: String? = nil
    var securityNoteIsSevere = false
    fileprivate let keyLine: String
    fileprivate let continuation: CheckedContinuation<Bool, Never>

    var isMismatch: Bool { previousFingerprint != nil }
}

/// Shared behaviour for sessions that run over SSH (terminal and SCP):
/// resolving the saved login, host-key verification, connect/disconnect and logging.
@MainActor
class SSHSessionModel: ObservableObject, Identifiable {
    let id = UUID()
    let startedAt = Date()
    @Published var connection: Connection
    @Published var status: SessionStatus = .idle
    @Published var hostKeyPrompt: HostKeyPrompt?
    @Published private(set) var isLogging = false
    /// Weak-crypto warnings for the current connection (SHA-1, short RSA keys). Shown as a banner.
    @Published private(set) var securityWarnings: [String] = []
    @Published var securityWarningsDismissed = false

    let credentials: CredentialStore
    let knownHosts: KnownHostsStore
    let connections: ConnectionStore

    var ssh: SSHConnection?
    var logger: SessionLogger?
    private(set) var username: String?

    init(connection: Connection, credentials: CredentialStore, knownHosts: KnownHostsStore, connections: ConnectionStore) {
        self.connection = connection
        self.credentials = credentials
        self.knownHosts = knownHosts
        self.connections = connections
    }

    var logFileURL: URL? { logger?.fileURL }

    // MARK: - Connect

    /// What the login prompt should ask for.
    @Published var loginPromptKind: LoginPromptKind = .password(prefill: nil)
    private var pendingKeyID: UUID?

    var sshKeys: SSHKeyStore { SSHKeyStore.shared }

    /// Subclasses can turn off key sign-in (e.g. when installing a key with a password).
    var allowsKeyAuth: Bool { true }
    /// Whether the login prompt offers "Save this login".
    var allowsSavingLogin: Bool { true }
    /// SCP sessions log only file transfers and their stats.
    var logsTransfersOnly: Bool { false }

    /// The library key this session will sign in with, if any:
    /// the profile's own key first, then the login's key.
    var effectiveKeyID: UUID? {
        guard allowsKeyAuth else { return nil }
        if let id = connection.sshKeyID { return id }
        if let credential = credentials.credential(id: connection.credentialID), credential.method == .privateKey {
            return credential.sshKeyID
        }
        return nil
    }

    /// Starts the session with the saved login / key, or asks for what is missing.
    func start() {
        guard !status.isLive else { return }
        let credential = credentials.credential(id: connection.credentialID)

        // 1. SSH key from the library.
        if let keyID = effectiveKeyID {
            guard let item = sshKeys.key(id: keyID) else {
                status = .failed("The SSH key chosen for this connection no longer exists. Edit the connection and pick another key.")
                return
            }
            do {
                let key = try sshKeys.loadPrivateKey(id: keyID)
                pendingKeyID = keyID
                if let user = credential?.username, !user.isEmpty {
                    Task { await connect(.privateKey(username: user, key: key)) }
                } else {
                    loginPromptKind = .keyUsername(keyName: item.name)
                    status = .needsCredentials
                }
            } catch {
                status = .failed(error.localizedDescription)
            }
            return
        }

        // 2. Saved password.
        if let credential, credential.method == .password,
           let password = credentials.secret(for: credential.id)?.password {
            Task { await connect(.password(username: credential.username, password: password)) }
            return
        }

        // 3. Ask.
        loginPromptKind = .password(prefill: credential?.username)
        status = .needsCredentials
    }

    /// Login typed into the prompt. Optionally saved and attached to this connection.
    func provideCredentials(username: String, password: String, save: Bool) {
        let saveIt = save && allowsSavingLogin
        switch loginPromptKind {
        case .keyUsername:
            guard let keyID = pendingKeyID else { return }
            do {
                let key = try sshKeys.loadPrivateKey(id: keyID)
                if saveIt {
                    let credential = Credential(label: "\(username)@\(connection.host)", username: username,
                                                method: .privateKey, sshKeyID: keyID,
                                                publicKeyLine: sshKeys.key(id: keyID)?.publicKeyLine)
                    try credentials.save(credential, secret: CredentialSecret())
                    connection.credentialID = credential.id
                    connections.upsert(connection)
                }
                Task { await connect(.privateKey(username: username, key: key)) }
            } catch {
                status = .failed(error.localizedDescription)
            }
        case .password:
            if saveIt {
                let credential = Credential(label: "\(username)@\(connection.host)", username: username, method: .password)
                do {
                    try credentials.save(credential, secret: CredentialSecret(password: password))
                    connection.credentialID = credential.id
                    connections.upsert(connection)
                } catch {
                    status = .failed(error.localizedDescription)
                    return
                }
            }
            Task { await connect(.password(username: username, password: password)) }
        }
    }

    func connect(_ auth: SSHAuthentication) async {
        status = .connecting
        username = auth.username
        let client = SSHConnection(host: connection.host, port: connection.port)
        ssh = client

        logger = SessionLogger.startIfEnabled(for: connection, username: auth.username)
        logger?.transfersOnly = logsTransfersOnly
        isLogging = logger != nil
        logger?.logEvent("Connecting to \(connection.host):\(connection.port) as \(auth.username)")

        do {
            try await client.connect(auth: auth, keepAliveSeconds: connection.keepAliveSeconds) { [weak self] key, algorithm in
                await self?.verifyHostKey(key, algorithm: algorithm) ?? false
            }
            logger?.logEvent("Authenticated")
            let warnings = client.security.warnings
            if client.security.usedLegacyRSALogin {
                logger?.logEvent("Signed in with legacy ssh-rsa (SHA-1): the server does not support rsa-sha2")
            }
            for w in warnings { logger?.logEvent("Security warning: \(w)") }
            securityWarnings = warnings
            securityWarningsDismissed = false
            connections.markConnected(id: connection.id)
            try await didAuthenticate(client)
            status = .connected
            let interval = connection.keepAliveSeconds
            if interval > 0 {
                logger?.logEvent("Keepalive every \(interval) s")
                client.startKeepAlive(every: interval) { [weak self] in
                    Task { @MainActor in self?.keepAliveTimedOut(after: interval * 3) }
                }
            }
        } catch {
            client.close()
            ssh = nil
            let message = error.localizedDescription
            logger?.logEvent("Connection failed: \(message)")
            logger?.close()
            logger = nil
            isLogging = false
            status = .failed(message)
        }
    }

    /// Subclasses open their channels here.
    func didAuthenticate(_ client: SSHConnection) async throws {}

    func disconnect() {
        ssh?.close()
        ssh = nil
        if status.isLive { status = .disconnected(nil) }
        finishLogging("Disconnected by user")
    }

    /// The server stopped answering keepalives: the connection is gone (network dropped,
    /// server down, or the Wi-Fi changed). Show it as disconnected so Reconnect appears.
    func keepAliveTimedOut(after seconds: Int) {
        guard status == .connected else { return }
        let reason = "No response from the server for \(seconds) seconds. The connection was lost."
        status = .disconnected(reason)
        ssh?.close()
        ssh = nil
        finishLogging(reason)
    }

    /// Called when the remote side closes the session.
    func remoteClosed(exitStatus: Int?) {
        guard status == .connected else { return }
        ssh?.close()
        ssh = nil
        let reason = exitStatus.map { "Remote session ended (exit status \($0))" } ?? "Remote session ended"
        status = .disconnected(reason)
        finishLogging(reason)
    }

    func finishLogging(_ reason: String) {
        logger?.close(reason: reason)
        logger = nil
        isLogging = false
    }

    // MARK: - Host keys

    private func verifyHostKey(_ key: NIOSSHPublicKey, algorithm: String) async -> Bool {
        let line = String(openSSHPublicKey: key)
        let check = knownHosts.check(host: connection.host, port: connection.port, keyLine: line)
        let fingerprint = KnownHostsStore.fingerprint(of: line)
        var type = String(line.split(separator: " ").first ?? "")
        var note: String?
        var severe = false
        if let bits = key.rsaKeySizeInBits {
            type = "RSA \(bits) (\(algorithm))"
            if bits < 2048 {
                severe = true
                note = "This server's RSA key is only \(bits) bits. Keys this short can be broken, so someone could impersonate this server. Only continue on a network you trust, and ask the administrator to replace the key."
            } else if algorithm == "ssh-rsa" {
                severe = true
                note = "This server only offers ssh-rsa, which signs with SHA-1. SHA-1 is weak and OpenSSH turned it off by default in 2021. The connection is still encrypted, but the server's identity check is weaker. Update the server if you can."
            } else {
                note = "This is an older RSA host key, but it's signed with \(algorithm == "rsa-sha2-256" ? "SHA-256" : "SHA-512"), which is secure."
            }
        }
        switch check {
        case .trusted:
            logger?.logEvent("Host key verified (\(type) \(fingerprint))")
            return true
        case .unknown, .mismatch:
            var previous: String?
            if case .mismatch(let p) = check { previous = p }
            let trusted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                hostKeyPrompt = HostKeyPrompt(
                    endpoint: KnownHostsStore.endpoint(host: connection.host, port: connection.port),
                    keyType: type, fingerprint: fingerprint, previousFingerprint: previous,
                    securityNote: note, securityNoteIsSevere: severe,
                    keyLine: line, continuation: cont)
            }
            logger?.logEvent(trusted ? "Host key accepted by user (\(type) \(fingerprint))" : "Host key rejected by user")
            return trusted
        }
    }

    func answerHostKeyPrompt(trust: Bool) {
        guard let prompt = hostKeyPrompt else { return }
        hostKeyPrompt = nil
        if trust {
            knownHosts.trust(host: connection.host, port: connection.port, keyLine: prompt.keyLine)
        }
        prompt.continuation.resume(returning: trust)
    }
}
