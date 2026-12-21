// End-to-end test of GreyLink's RSA additions to SwiftNIO SSH against a real OpenSSH server.
//
// Usage:
//   RSAHarness connect  <port> <user> <keyfile> <expect-host-alg> <expect-login-alg> [expect-bits]
//   RSAHarness generate <out-keyfile>          (writes a new 3072-bit RSA key in OpenSSH format)
//   RSAHarness expect-fail <port> <user> <keyfile> <expected-error-substring>
import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import Crypto

// MARK: - Key files (same formats GreyLink accepts)

enum KeyFile {
    static func load(_ path: String) throws -> NIOSSHPrivateKey {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        if text.contains("BEGIN OPENSSH PRIVATE KEY") { return try parseOpenSSH(text) }
        if text.contains("BEGIN RSA PRIVATE KEY") || text.contains("BEGIN PRIVATE KEY") {
            return try NIOSSHPrivateKey(rsaPEMRepresentation: text)
        }
        throw Failure("unrecognised key file \(path)")
    }

    static func parseOpenSSH(_ text: String) throws -> NIOSSHPrivateKey {
        let body = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body) else { throw Failure("bad base64") }
        var r = Reader(Array(data))
        guard r.raw(15) == Array("openssh-key-v1".utf8) + [0] else { throw Failure("bad magic") }
        guard try r.string() == "none", try r.string() == "none" else { throw Failure("encrypted key") }
        _ = try r.bytes()
        let count = try r.u32()
        for _ in 0..<count { _ = try r.bytes() }
        var p = Reader(try r.bytes())
        _ = try p.u32(); _ = try p.u32()
        let type = try p.string()
        switch type {
        case "ssh-rsa":
            let n = try p.bytes(), e = try p.bytes(), d = try p.bytes()
            _ = try p.bytes()                                  // iqmp
            let pp = try p.bytes(), q = try p.bytes()
            return try NIOSSHPrivateKey(rsaModulus: n, publicExponent: e, privateExponent: d, prime1: pp, prime2: q)
        case "ssh-ed25519":
            _ = try p.bytes()
            let secret = try p.bytes()
            return NIOSSHPrivateKey(ed25519Key: try .init(rawRepresentation: secret[0..<32]))
        default:
            throw Failure("unsupported key type \(type)")
        }
    }

    /// OpenSSH private key file for an RSA key (the format GreyLink saves).
    static func writeOpenSSH(_ key: NIOSSHPrivateKey, comment: String) throws -> String {
        guard let c = key.rsaComponents else { throw Failure("not RSA") }
        var pub = Writer()
        pub.string("ssh-rsa"); pub.mpint(c.publicExponent); pub.mpint(c.modulus)
        var priv = Writer()
        let check = UInt32.random(in: .min ... .max)
        priv.u32(check); priv.u32(check)
        priv.string("ssh-rsa")
        priv.mpint(c.modulus); priv.mpint(c.publicExponent); priv.mpint(c.privateExponent)
        priv.mpint(c.coefficient); priv.mpint(c.prime1); priv.mpint(c.prime2)
        priv.string(comment)
        var pad: UInt8 = 1
        while priv.bytes.count % 8 != 0 { priv.bytes.append(pad); pad += 1 }
        var file = Writer()
        file.bytes += Array("openssh-key-v1".utf8) + [0]
        file.string("none"); file.string("none"); file.string("")
        file.u32(1); file.data(pub.bytes); file.data(priv.bytes)
        let b64 = Data(file.bytes).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(b64)\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    struct Reader {
        let b: [UInt8]; var i = 0
        init(_ b: [UInt8]) { self.b = b }
        mutating func raw(_ n: Int) -> [UInt8]? { guard i + n <= b.count else { return nil }; defer { i += n }; return Array(b[i..<i + n]) }
        mutating func u32() throws -> UInt32 {
            guard let x = raw(4) else { throw Failure("short") }
            return UInt32(x[0]) << 24 | UInt32(x[1]) << 16 | UInt32(x[2]) << 8 | UInt32(x[3])
        }
        mutating func bytes() throws -> [UInt8] { let n = Int(try u32()); guard let x = raw(n) else { throw Failure("short") }; return x }
        mutating func string() throws -> String { String(decoding: try bytes(), as: UTF8.self) }
    }

    struct Writer {
        var bytes: [UInt8] = []
        mutating func u32(_ v: UInt32) { bytes += [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
        mutating func data(_ d: [UInt8]) { u32(UInt32(d.count)); bytes += d }
        mutating func string(_ s: String) { data(Array(s.utf8)) }
        mutating func mpint(_ v: [UInt8]) {
            var x = Array(v.drop(while: { $0 == 0 }))
            if let f = x.first, f & 0x80 != 0 { x.insert(0, at: 0) }
            data(x)
        }
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

// MARK: - SSH plumbing

final class HostKeyRecorder: NIOSSHClientServerAuthenticationDelegateWithAlgorithm, @unchecked Sendable {
    var algorithm: String?
    var key: NIOSSHPublicKey?
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.fail(Failure("legacy delegate method called — algorithm-aware method was skipped"))
    }
    func validateHostKey(hostKey: NIOSSHPublicKey, signatureAlgorithm: String, validationCompletePromise: EventLoopPromise<Void>) {
        self.algorithm = signatureAlgorithm
        self.key = hostKey
        validationCompletePromise.succeed(())
    }
}

/// Offers the key with rsa-sha2-512 first, then (for RSA) falls back to ssh-rsa — as GreyLink does.
final class KeyLogin: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let user: String
    var offers: [NIOSSHPrivateKey]
    var lastOffered: NIOSSHPrivateKey?
    init(user: String, key: NIOSSHPrivateKey) {
        self.user = user
        self.offers = key.rsaSignatureAlgorithm == nil ? [key] : [key, key.withRSASignatureAlgorithm(.sha1)]
    }
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !offers.isEmpty, availableMethods.contains(.publicKey) else { nextChallengePromise.succeed(nil); return }
        let key = offers.removeFirst()
        lastOffered = key
        nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

final class AuthWatcher: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    let promise: EventLoopPromise<Void>
    var done = false
    init(_ p: EventLoopPromise<Void>) { promise = p }
    func finish(_ r: Result<Void, Error>) { guard !done else { return }; done = true; promise.completeWith(r) }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { finish(.success(())) }
        context.fireUserInboundEventTriggered(event)
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) { finish(.failure(error)); context.close(promise: nil) }
    func channelInactive(context: ChannelHandlerContext) { finish(.failure(Failure("connection closed"))); context.fireChannelInactive() }
}

final class ExecHandler: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData
    let command: String
    let done: EventLoopPromise<String>
    var output = ""
    init(_ command: String, _ done: EventLoopPromise<String>) { self.command = command; self.done = done }
    func handlerAdded(context: ChannelHandlerContext) {
        _ = context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
    }
    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let msg = unwrapInboundIn(data)
        if case .byteBuffer(var b) = msg.data, msg.type == .channel { output += b.readString(length: b.readableBytes) ?? "" }
    }
    func channelInactive(context: ChannelHandlerContext) { done.succeed(output) }
    func errorCaught(context: ChannelHandlerContext, error: Error) { done.fail(error); context.close(promise: nil) }
}

struct Result_ { let output: String; let hostAlgorithm: String; let hostKeyBits: Int?; let loginAlgorithm: String }

func connect(port: Int, user: String, key: NIOSSHPrivateKey, command: String) throws -> Result_ {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    defer { try? group.syncShutdownGracefully() }
    let hostKeys = HostKeyRecorder()
    let login = KeyLogin(user: user, key: key)
    let authDone = group.next().makePromise(of: Void.self)
    let channel = try ClientBootstrap(group: group)
        .channelInitializer { ch in
            ch.eventLoop.makeCompletedFuture {
                try ch.pipeline.syncOperations.addHandler(NIOSSHHandler(
                    role: .client(.init(userAuthDelegate: login, serverAuthDelegate: hostKeys)),
                    allocator: ch.allocator, inboundChildChannelInitializer: nil))
                try ch.pipeline.syncOperations.addHandler(AuthWatcher(authDone))
            }
        }
        .connect(host: "127.0.0.1", port: port).wait()
    try authDone.futureResult.wait()
    let outputPromise = channel.eventLoop.makePromise(of: String.self)
    let child = channel.eventLoop.makePromise(of: Channel.self)
    channel.eventLoop.execute {
        do {
            let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            ssh.createChannel(child, channelType: .session) { c, _ in
                c.eventLoop.makeCompletedFuture { try c.pipeline.syncOperations.addHandler(ExecHandler(command, outputPromise)) }
            }
        } catch { child.fail(error) }
    }
    _ = try child.futureResult.wait()
    let output = try outputPromise.futureResult.wait()
    // GreyLink keepalive: the server must answer keepalive@openssh.com.
    let keepAlive = channel.eventLoop.makePromise(of: Void.self)
    channel.eventLoop.execute {
        do {
            try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self).sendKeepAlive(promise: keepAlive)
        } catch { keepAlive.fail(error) }
    }
    let timeout = channel.eventLoop.scheduleTask(in: .seconds(10)) { keepAlive.fail(Failure("keepalive not answered within 10 s")) }
    try keepAlive.futureResult.wait()
    timeout.cancel()
    print("keepalive: answered")
    try? channel.close().wait()
    return Result_(output: output.trimmingCharacters(in: .whitespacesAndNewlines),
                   hostAlgorithm: hostKeys.algorithm ?? "?",
                   hostKeyBits: hostKeys.key?.rsaKeySizeInBits,
                   loginAlgorithm: login.lastOffered.map { $0.rsaSignatureAlgorithm?.rawValue ?? "non-RSA" } ?? "?")
}

// MARK: - Main

let args = CommandLine.arguments
func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: \(message)"); exit(1) } }

do {
    switch args.count > 1 ? args[1] : "" {
    case "connect":
        let port = Int(args[2])!, user = args[3], keyPath = args[4], wantHost = args[5], wantLogin = args[6]
        let key = try KeyFile.load(keyPath)
        let r = try connect(port: port, user: user, key: key, command: "echo greylink-rsa-ok")
        print("host-key algorithm: \(r.hostAlgorithm)  rsa bits: \(r.hostKeyBits.map(String.init) ?? "-")  login: \(r.loginAlgorithm)  output: \(r.output)")
        check(r.output == "greylink-rsa-ok", "unexpected command output '\(r.output)'")
        check(r.hostAlgorithm == wantHost, "host-key algorithm \(r.hostAlgorithm), expected \(wantHost)")
        check(r.loginAlgorithm == wantLogin, "login algorithm \(r.loginAlgorithm), expected \(wantLogin)")
        if args.count > 7 { check(r.hostKeyBits == Int(args[7]), "host key bits \(String(describing: r.hostKeyBits)), expected \(args[7])") }
        print("PASS")
    case "generate":
        let key = try NIOSSHPrivateKey(generatingRSAKeyWithBits: 3072)
        try KeyFile.writeOpenSSH(key, comment: "greylink-generated").write(toFile: args[2], atomically: true, encoding: .utf8)
        print(String(openSSHPublicKey: key.publicKey))
        print("PASS")
    case "expect-fail":
        let port = Int(args[2])!, user = args[3], key = try KeyFile.load(args[4]), want = args[5]
        do {
            _ = try connect(port: port, user: user, key: key, command: "true")
            print("FAIL: connection unexpectedly succeeded"); exit(1)
        } catch {
            print("error: \(error)")
            check("\(error)".contains(want), "error does not mention '\(want)'")
            print("PASS")
        }
    default:
        print("usage: RSAHarness connect|generate|expect-fail …"); exit(2)
    }
} catch {
    print("FAIL: \(error)")
    exit(1)
}
