// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import NIOCore
import NIOSSH
import NIOTransportServices
import Network

enum SSHAuthentication {
    case password(username: String, password: String)
    case privateKey(username: String, key: NIOSSHPrivateKey)

    var username: String {
        switch self {
        case .password(let u, _), .privateKey(let u, _): return u
        }
    }
}

enum SSHError: LocalizedError {
    case notConnected
    case connectionClosed
    case authenticationFailed
    case methodNotOffered(String)
    case hostKeyRejected
    case invalidChannelType
    case channelRequestFailed
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected."
        case .connectionClosed: return "The connection was closed by the remote host."
        case .authenticationFailed: return "Authentication failed. Check the username, password or key."
        case .methodNotOffered(let m): return "The server does not accept \(m) authentication."
        case .hostKeyRejected: return "The host key was not trusted."
        case .invalidChannelType: return "The server opened an unexpected channel type."
        case .channelRequestFailed: return "The server refused the session request."
        case .remote(let message): return message
        }
    }

    /// Turns SwiftNIO SSH's terse errors ("NIOSSHError.keyExchangeNegotiationFailure") into
    /// something a person can act on. Unknown errors pass through unchanged.
    static func friendly(_ error: Error) -> Error {
        guard let e = error as? NIOSSHError else { return error }
        let details = e.diagnosticDetails.map { "\n\nDetails: \($0)" } ?? ""
        switch e.type {
        case .keyExchangeNegotiationFailure:
            return SSHError.remote("GreyLink and the server have no encryption settings in common. GreyLink supports curve25519/ECDH key exchange, AES-GCM ciphers and Ed25519, ECDSA or RSA host keys. Very old servers (OpenSSH before 6.5) may need updating.\(details)")
        case .unsupportedVersion:
            return SSHError.remote("The server doesn't speak SSH protocol 2.0.\(details)")
        case .tcpShutdown:
            return SSHError.connectionClosed
        case .invalidExchangeHashSignature, .invalidHostKeyForKeyExchange:
            return SSHError.remote("The server's identity check failed — its host key signature didn't verify. This can mean a misconfigured server or someone intercepting the connection.\(details)")
        case .invalidUserAuthSignature:
            return SSHError.remote("The server rejected the key's signature.\(details)")
        case .unknownPublicKey, .unknownSignature:
            return SSHError.remote("The server used a key type GreyLink doesn't support.\(details)")
        case .protocolViolation, .invalidSSHMessage, .invalidPacketFormat, .unknownPacketType:
            return SSHError.remote("The server sent something unexpected (SSH protocol error). \(e)")
        default:
            return SSHError.remote("SSH error: \(e)")
        }
    }
}

/// Asked once per connection with the server's host key and the signature algorithm it
/// proved itself with (e.g. "ssh-ed25519", "rsa-sha2-512", "ssh-rsa"). Return `true` to continue.
typealias HostKeyVerifier = @Sendable (NIOSSHPublicKey, String) async -> Bool

/// Weak-crypto findings for one connection, shown as a warning banner and written to the log.
struct SSHSecurityReport: Sendable {
    var hostKeyAlgorithm = ""
    var hostKeyRSABits: Int?
    var loginKeyRSABits: Int?
    var usedLegacyRSALogin = false

    var warnings: [String] {
        var w: [String] = []
        if hostKeyAlgorithm == "ssh-rsa" {
            w.append("The server proved its identity with ssh-rsa, which uses SHA-1. SHA-1 signatures can be forged by a well-funded attacker. Update the server to OpenSSH 7.2 or later.")
        }
        if let bits = hostKeyRSABits, bits < 2048 {
            w.append("The server's RSA host key is only \(bits) bits, which is too short to be safe. Ask the administrator to create a 3072-bit RSA or an Ed25519 host key.")
        }
        if usedLegacyRSALogin {
            w.append("Your RSA key was accepted only with ssh-rsa (SHA-1) because the server doesn't support rsa-sha2. Update the server, or use an Ed25519 key.")
        }
        return w
    }
}

/// One TCP + SSH transport connection. Multiple session channels (shell, exec)
/// can be opened on it.
final class SSHConnection: @unchecked Sendable {
    /// One shared Network.framework event loop for the whole app.
    static let group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .userInitiated)

    let host: String
    let port: Int
    private var channel: Channel?
    private var keepAliveTask: RepeatedTask?
    /// Filled in once `connect` succeeds.
    private(set) var security = SSHSecurityReport()

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    var isActive: Bool { channel?.isActive ?? false }

    /// Opens the TCP connection, verifies the host key and authenticates.
    func connect(auth: SSHAuthentication, keepAliveSeconds: Int = 30,
                 verifyHostKey: @escaping HostKeyVerifier) async throws {
        let authDone = Self.group.next().makePromise(of: Void.self)
        let userAuth = OneShotUserAuthDelegate(auth: auth)
        let serverAuth = HostKeyDelegate(verify: verifyHostKey)

        let bootstrap = NIOTSConnectionBootstrap(group: Self.group)
            .connectTimeout(.seconds(15))
            .tcpOptions(Self.tcpOptions(keepAlive: keepAliveSeconds > 0))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(
                        role: .client(.init(userAuthDelegate: userAuth, serverAuthDelegate: serverAuth)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(AuthWatcher(promise: authDone))
                }
            }

        let channel = try await bootstrap.connect(host: host, port: port).get()
        self.channel = channel
        do {
            try await authDone.futureResult.get()
        } catch {
            try? await channel.close().get()
            self.channel = nil
            if serverAuth.rejected { throw SSHError.hostKeyRejected }
            if let reason = userAuth.failureReason { throw reason }
            if userAuth.exhausted { throw SSHError.authenticationFailed }
            throw SSHError.friendly(error)
        }
        var report = SSHSecurityReport()
        report.hostKeyAlgorithm = serverAuth.signatureAlgorithm ?? ""
        report.hostKeyRSABits = serverAuth.hostKey?.rsaKeySizeInBits
        report.usedLegacyRSALogin = userAuth.usedLegacyRSA
        if case .privateKey(_, let key) = auth { report.loginKeyRSABits = key.rsaKeySizeInBits }
        security = report
    }

    /// Opens an interactive shell with a pseudo-terminal.
    func openShell(term: String,
                   cols: Int,
                   rows: Int,
                   onData: @escaping @Sendable ([UInt8]) -> Void,
                   onClose: @escaping @Sendable (Int?) -> Void) async throws -> SSHShellChannel {
        let child = try await openSessionChannel(
            mode: .shell(term: term, cols: cols, rows: rows),
            onData: { bytes, _ in onData(bytes) },
            onClose: onClose)
        return SSHShellChannel(channel: child)
    }

    /// Runs a command and gives byte-level access to its stdin/stdout (used by SCP).
    func openExec(_ command: String) async throws -> SSHExecChannel {
        let exec = SSHExecChannel()
        let child = try await openSessionChannel(
            mode: .exec(command),
            onData: { bytes, isStdErr in
                if isStdErr { exec.appendStdErr(bytes) } else { exec.append(bytes) }
            },
            onClose: { status in exec.markClosed(exitStatus: status) })
        exec.channel = child
        return exec
    }

    /// Runs a command to completion and returns its stdout as text.
    func run(_ command: String) async throws -> (output: String, errorOutput: String, exitStatus: Int?) {
        let exec = try await openExec(command)
        try await exec.sendEOF()
        let out = try await exec.readToEnd()
        return (String(decoding: out, as: UTF8.self), exec.stderrText, exec.exitStatus)
    }

    func close() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
        channel?.close(promise: nil)
        channel = nil
    }

    // MARK: - Keepalive

    /// TCP keepalive as a backup: after 60 s of silence the network stack probes every 15 s
    /// and drops the connection after 4 unanswered probes.
    private static func tcpOptions(keepAlive: Bool) -> NWProtocolTCP.Options {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true                 // interactive typing: send keystrokes immediately
        if keepAlive {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 60
            tcp.keepaliveInterval = 15
            tcp.keepaliveCount = 4
        }
        return tcp
    }

    /// SSH keepalive, like OpenSSH's ServerAliveInterval / ServerAliveCountMax: every `seconds`,
    /// ask the server "are you there?" inside the encrypted connection. Keeps routers and
    /// firewalls from dropping an idle session, and notices a dead connection: after `maxMissed`
    /// unanswered keepalives in a row, `onTimeout` is called.
    func startKeepAlive(every seconds: Int, maxMissed: Int = 3, onTimeout: @escaping @Sendable () -> Void) {
        keepAliveTask?.cancel()
        guard seconds > 0, let channel else { return }
        let state = KeepAliveState()
        let interval = TimeAmount.seconds(Int64(seconds))
        keepAliveTask = channel.eventLoop.scheduleRepeatedTask(initialDelay: interval, delay: interval) { task in
            guard channel.isActive,
                  let ssh = try? channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self) else {
                task.cancel()
                return
            }
            if state.unanswered >= maxMissed {
                task.cancel()
                onTimeout()
                return
            }
            state.unanswered += 1
            let reply = channel.eventLoop.makePromise(of: Void.self)
            reply.futureResult.whenSuccess { state.unanswered = 0 }
            ssh.sendKeepAlive(promise: reply)
        }
    }

    // MARK: - Channels

    private func openSessionChannel(mode: SessionChannelHandler.Mode,
                                    onData: @escaping @Sendable ([UInt8], Bool) -> Void,
                                    onClose: @escaping @Sendable (Int?) -> Void) async throws -> Channel {
        guard let channel, channel.isActive else { throw SSHError.notConnected }
        let ready = channel.eventLoop.makePromise(of: Void.self)
        let childPromise = channel.eventLoop.makePromise(of: Channel.self)

        channel.eventLoop.execute {
            do {
                let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                ssh.createChannel(childPromise, channelType: .session) { child, type in
                    guard type == .session else {
                        return child.eventLoop.makeFailedFuture(SSHError.invalidChannelType)
                    }
                    return child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(
                            SessionChannelHandler(mode: mode, ready: ready, onData: onData, onClose: onClose))
                    }
                }
            } catch {
                childPromise.fail(error)
            }
        }

        let child = try await childPromise.futureResult.get()
        try await ready.futureResult.get()
        return child
    }
}

/// An open interactive shell.
final class SSHShellChannel: @unchecked Sendable {
    let channel: Channel

    init(channel: Channel) { self.channel = channel }

    func write(_ bytes: [UInt8]) {
        guard channel.isActive else { return }
        channel.writeAndFlush(channel.allocator.buffer(bytes: bytes), promise: nil)
    }

    func resize(cols: Int, rows: Int) {
        guard channel.isActive else { return }
        let request = SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: cols, terminalRowHeight: rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0)
        channel.triggerUserOutboundEvent(request, promise: nil)
    }

    func close() {
        channel.close(promise: nil)
    }
}

// MARK: - NIO handlers & delegates

/// Offers the configured credential once. A second request means it was rejected.
/// RSA keys are the exception: they are offered with rsa-sha2-512 first and, if the server
/// refuses that, once more with legacy ssh-rsa (SHA-1) for servers older than OpenSSH 7.2.
final class OneShotUserAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let auth: SSHAuthentication
    private(set) var exhausted = false
    private(set) var failureReason: SSHError?
    private(set) var usedLegacyRSA = false
    private var offered = false

    init(auth: SSHAuthentication) { self.auth = auth }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        if offered {
            if case .privateKey(let username, let key) = auth,
               let alg = key.rsaSignatureAlgorithm, !alg.isLegacySHA1, !usedLegacyRSA,
               availableMethods.contains(.publicKey) {
                usedLegacyRSA = true   // only true if the server then accepts it
                nextChallengePromise.succeed(.init(username: username, serviceName: "",
                                                   offer: .privateKey(.init(privateKey: key.withRSASignatureAlgorithm(.sha1)))))
                return
            }
            usedLegacyRSA = false
            exhausted = true
            nextChallengePromise.succeed(nil)
            return
        }
        offered = true
        switch auth {
        case .password(let username, let password):
            guard availableMethods.contains(.password) else {
                exhausted = true
                failureReason = .methodNotOffered("password")
                nextChallengePromise.fail(SSHError.methodNotOffered("password"))
                return
            }
            nextChallengePromise.succeed(.init(username: username, serviceName: "",
                                               offer: .password(.init(password: password))))
        case .privateKey(let username, let key):
            guard availableMethods.contains(.publicKey) else {
                exhausted = true
                failureReason = .methodNotOffered("public key")
                nextChallengePromise.fail(SSHError.methodNotOffered("public key"))
                return
            }
            nextChallengePromise.succeed(.init(username: username, serviceName: "",
                                               offer: .privateKey(.init(privateKey: key))))
        }
    }
}

/// Defers the host-key decision to the app (known-hosts store + user prompt).
final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegateWithAlgorithm, @unchecked Sendable {
    private let verify: HostKeyVerifier
    private(set) var rejected = false
    private(set) var hostKey: NIOSSHPublicKey?
    private(set) var signatureAlgorithm: String?

    init(verify: @escaping HostKeyVerifier) { self.verify = verify }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        // Not called: the key exchange uses the algorithm-aware method below.
        validateHostKey(hostKey: hostKey, signatureAlgorithm: "", validationCompletePromise: validationCompletePromise)
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, signatureAlgorithm: String,
                         validationCompletePromise: EventLoopPromise<Void>) {
        self.hostKey = hostKey
        self.signatureAlgorithm = signatureAlgorithm
        Task {
            if await verify(hostKey, signatureAlgorithm) {
                validationCompletePromise.succeed(())
            } else {
                rejected = true
                validationCompletePromise.fail(SSHError.hostKeyRejected)
            }
        }
    }
}

/// Completes `promise` once user authentication succeeds (or the connection dies).
final class AuthWatcher: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    private let promise: EventLoopPromise<Void>
    private var done = false

    init(promise: EventLoopPromise<Void>) { self.promise = promise }

    private func finish(_ result: Result<Void, Error>) {
        guard !done else { return }
        done = true
        promise.completeWith(result)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { finish(.success(())) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(SSHError.connectionClosed))
        context.fireChannelInactive()
    }
}

/// Handles one SSH "session" channel: requests a PTY+shell or an exec,
/// forwards data both ways and reports exit status.
final class SessionChannelHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    enum Mode {
        case shell(term: String, cols: Int, rows: Int)
        case exec(String)
    }

    private let mode: Mode
    private let ready: EventLoopPromise<Void>
    private let onData: @Sendable ([UInt8], Bool) -> Void
    private let onClose: @Sendable (Int?) -> Void
    private var pendingReplies: Int
    private var readyDone = false
    private var exitStatus: Int?

    init(mode: Mode,
         ready: EventLoopPromise<Void>,
         onData: @escaping @Sendable ([UInt8], Bool) -> Void,
         onClose: @escaping @Sendable (Int?) -> Void) {
        self.mode = mode
        self.ready = ready
        self.onData = onData
        self.onClose = onClose
        if case .shell = mode { pendingReplies = 2 } else { pendingReplies = 1 }
    }

    private func completeReady(_ result: Result<Void, Error>) {
        guard !readyDone else { return }
        readyDone = true
        ready.completeWith(result)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { [weak self] error in
            self?.completeReady(.failure(error))
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        switch mode {
        case .shell(let term, let cols, let rows):
            let pty = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true,
                term: term,
                terminalCharacterWidth: cols,
                terminalRowHeight: rows,
                terminalPixelWidth: 0,
                terminalPixelHeight: 0,
                terminalModes: .init([:]))
            context.triggerUserOutboundEvent(pty, promise: nil)
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
        case .exec(let command):
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
        }
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            pendingReplies -= 1
            if pendingReplies == 0 { completeReady(.success(())) }
        case is ChannelFailureEvent:
            completeReady(.failure(SSHError.channelRequestFailed))
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus:
            exitStatus = status.exitStatus
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(var buffer) = message.data,
              let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
        switch message.type {
        case .channel: onData(bytes, false)
        case .stdErr: onData(bytes, true)
        default: break
        }
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let buffer = unwrapOutboundIn(data)
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: promise)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        completeReady(.failure(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        completeReady(.failure(SSHError.connectionClosed))
        onClose(exitStatus)
        context.fireChannelInactive()
    }
}

/// Keepalive bookkeeping, only touched on the channel's event loop.
private final class KeepAliveState: @unchecked Sendable {
    var unanswered = 0
}
