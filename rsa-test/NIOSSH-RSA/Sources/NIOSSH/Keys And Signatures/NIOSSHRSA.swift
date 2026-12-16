//===----------------------------------------------------------------------===//
//
// GreyLink addition to SwiftNIO SSH: RSA keys and signatures.
//
//   Host keys   ssh-rsa, verified with rsa-sha2-512, rsa-sha2-256 or ssh-rsa (SHA-1, legacy)
//   Login keys  RSA private keys, signed with rsa-sha2-512 by default
//
// RSA keys from 1024 bits are accepted (older servers and network devices still use
// them); apps should warn about keys under 2048 bits and about SHA-1 signatures.
//
// SPDX-License-Identifier: Apache-2.0 (same as SwiftNIO SSH)
//
//===----------------------------------------------------------------------===//

@preconcurrency import Crypto
@preconcurrency import _CryptoExtras
import Foundation
import NIOCore

/// RSA signature algorithms (RFC 8332).
public enum NIOSSHRSASignatureAlgorithm: String, Sendable, CaseIterable {
    /// RSA with SHA-512 — preferred.
    case sha512 = "rsa-sha2-512"
    /// RSA with SHA-256.
    case sha256 = "rsa-sha2-256"
    /// RSA with SHA-1 — legacy, considered weak.
    case sha1 = "ssh-rsa"

    init?<Bytes: Collection>(identifier: Bytes) where Bytes.Element == UInt8 {
        guard let match = Self.allCases.first(where: { $0.rawValue.utf8.elementsEqual(identifier) }) else { return nil }
        self = match
    }

    /// True for the legacy SHA-1 variant.
    public var isLegacySHA1: Bool { self == .sha1 }
}

/// An RSA public key with its raw SSH components.
internal struct NIOSSHRSAPublicKey: @unchecked Sendable {
    let key: _RSA.Signing.PublicKey
    /// Big-endian modulus and exponent without leading zero bytes.
    let modulus: [UInt8]
    let exponent: [UInt8]
    /// Algorithm to name when this key is used for logging in (public-key user auth).
    var userAuthAlgorithm: NIOSSHRSASignatureAlgorithm = .sha512

    var keySizeInBits: Int { self.key.keySizeInBits }

    init(modulus: [UInt8], exponent: [UInt8]) throws {
        let n = Array(modulus.drop(while: { $0 == 0 }))
        let e = Array(exponent.drop(while: { $0 == 0 }))
        guard !n.isEmpty, !e.isEmpty else { throw NIOSSHError.invalidOpenSSHPublicKey(reason: "empty RSA key component") }
        // The "unsafe" initializer accepts keys from 1024 bits; callers warn about < 2048.
        self.key = try _RSA.Signing.PublicKey(unsafeDERRepresentation: DER.rsaPublicKey(modulus: n, exponent: e))
        self.modulus = n
        self.exponent = e
    }

    init(_ key: _RSA.Signing.PublicKey) throws {
        let (n, e) = try DER.parseRSAPublicKey(Array(key.pkcs1DERRepresentation))
        self.key = key
        self.modulus = n
        self.exponent = e
    }

    /// Verifies an RSA signature over `message` (the message is hashed here).
    func isValidSignature<Message: DataProtocol>(
        _ signature: [UInt8], algorithm: NIOSSHRSASignatureAlgorithm, message: Message
    ) -> Bool {
        // Some servers drop leading zero bytes; RSA verification needs the full modulus length.
        let length = (self.keySizeInBits + 7) / 8
        guard signature.count <= length else { return false }
        let padded = [UInt8](repeating: 0, count: length - signature.count) + signature
        let sig = _RSA.Signing.RSASignature(rawRepresentation: padded)
        switch algorithm {
        case .sha512: return self.key.isValidSignature(sig, for: SHA512.hash(data: message), padding: .insecurePKCS1v1_5)
        case .sha256: return self.key.isValidSignature(sig, for: SHA256.hash(data: message), padding: .insecurePKCS1v1_5)
        case .sha1: return self.key.isValidSignature(sig, for: Insecure.SHA1.hash(data: message), padding: .insecurePKCS1v1_5)
        }
    }
}

extension NIOSSHRSAPublicKey: Hashable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.modulus == rhs.modulus && lhs.exponent == rhs.exponent
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(self.modulus)
        hasher.combine(self.exponent)
    }
}

/// An RSA private key and the signature algorithm it signs with.
internal struct NIOSSHRSAPrivateKey: @unchecked Sendable {
    let key: _RSA.Signing.PrivateKey
    var algorithm: NIOSSHRSASignatureAlgorithm
    private let publicBase: NIOSSHRSAPublicKey

    init(key: _RSA.Signing.PrivateKey, algorithm: NIOSSHRSASignatureAlgorithm) throws {
        self.key = key
        self.algorithm = algorithm
        self.publicBase = try NIOSSHRSAPublicKey(key.publicKey)
    }

    func sign<Message: DataProtocol>(_ message: Message) throws -> NIOSSHSignature {
        let signature: _RSA.Signing.RSASignature
        switch self.algorithm {
        case .sha512: signature = try self.key.signature(for: SHA512.hash(data: message), padding: .insecurePKCS1v1_5)
        case .sha256: signature = try self.key.signature(for: SHA256.hash(data: message), padding: .insecurePKCS1v1_5)
        case .sha1: signature = try self.key.signature(for: Insecure.SHA1.hash(data: message), padding: .insecurePKCS1v1_5)
        }
        return NIOSSHSignature(backingSignature: .rsa(Array(signature.rawRepresentation), self.algorithm))
    }

    /// The public half, naming this key's algorithm for logins.
    var publicKey: NIOSSHRSAPublicKey {
        var pub = self.publicBase
        pub.userAuthAlgorithm = self.algorithm
        return pub
    }
}

// MARK: - Public API

extension NIOSSHPrivateKey {
    /// An RSA private key from its components (big-endian bytes), as stored in an OpenSSH key file.
    /// Requires at least 2048 bits. `algorithm` selects how logins are signed.
    public init(rsaModulus n: [UInt8], publicExponent e: [UInt8], privateExponent d: [UInt8],
                prime1 p: [UInt8], prime2 q: [UInt8],
                algorithm: NIOSSHRSASignatureAlgorithm = .sha512) throws {
        let key = try _RSA.Signing.PrivateKey(n: n, e: e, d: d, p: p, q: q)
        self.init(rsaBacking: try NIOSSHRSAPrivateKey(key: key, algorithm: algorithm))
    }

    /// An RSA private key from PEM ("BEGIN RSA PRIVATE KEY" / "BEGIN PRIVATE KEY").
    /// Requires at least 2048 bits.
    public init(rsaPEMRepresentation pem: String, algorithm: NIOSSHRSASignatureAlgorithm = .sha512) throws {
        let key = try _RSA.Signing.PrivateKey(pemRepresentation: pem)
        self.init(rsaBacking: try NIOSSHRSAPrivateKey(key: key, algorithm: algorithm))
    }

    /// Generates a new RSA key (2048, 3072 or 4096 bits).
    public init(generatingRSAKeyWithBits bits: Int, algorithm: NIOSSHRSASignatureAlgorithm = .sha512) throws {
        let key = try _RSA.Signing.PrivateKey(keySize: .init(bitCount: bits))
        self.init(rsaBacking: try NIOSSHRSAPrivateKey(key: key, algorithm: algorithm))
    }

    /// The numbers that make up an RSA private key, for saving it in OpenSSH format.
    /// nil for other key types.
    public var rsaComponents: NIOSSHRSAPrivateKeyComponents? {
        guard case .rsa(let rsa) = self.backingKey else { return nil }
        return try? DER.parseRSAPrivateKey(Array(rsa.key.derRepresentation))
    }

    /// The same RSA key, signing logins with a different algorithm (e.g. falling back to
    /// `ssh-rsa` for very old servers). Non-RSA keys are returned unchanged.
    public func withRSASignatureAlgorithm(_ algorithm: NIOSSHRSASignatureAlgorithm) -> NIOSSHPrivateKey {
        guard case .rsa(var rsa) = self.backingKey else { return self }
        rsa.algorithm = algorithm
        return NIOSSHPrivateKey(rsaBacking: rsa)
    }

    /// RSA key size in bits, or nil for other key types.
    public var rsaKeySizeInBits: Int? {
        if case .rsa(let rsa) = self.backingKey { return rsa.key.keySizeInBits }
        return nil
    }

    /// The login signature algorithm of an RSA key, or nil for other key types.
    public var rsaSignatureAlgorithm: NIOSSHRSASignatureAlgorithm? {
        if case .rsa(let rsa) = self.backingKey { return rsa.algorithm }
        return nil
    }
}

/// RSA private key numbers (big-endian, no leading zeros).
public struct NIOSSHRSAPrivateKeyComponents: Sendable {
    public let modulus: [UInt8]
    public let publicExponent: [UInt8]
    public let privateExponent: [UInt8]
    public let prime1: [UInt8]
    public let prime2: [UInt8]
    /// (inverse of prime2) mod prime1 — OpenSSH's "iqmp".
    public let coefficient: [UInt8]
}

extension NIOSSHPublicKey {
    /// True for RSA keys ("ssh-rsa").
    public var isRSA: Bool {
        if case .rsa = self.backingKey { return true }
        return false
    }

    /// RSA key size in bits, or nil for other key types.
    public var rsaKeySizeInBits: Int? {
        if case .rsa(let rsa) = self.backingKey { return rsa.keySizeInBits }
        return nil
    }

    static let rsaPublicKeyPrefix = "ssh-rsa".utf8

    /// The algorithm name used when this key logs in (differs from the key type for RSA).
    var userAuthAlgorithmName: String.UTF8View {
        if case .rsa(let rsa) = self.backingKey { return rsa.userAuthAlgorithm.rawValue.utf8 }
        return self.keyPrefix
    }

    /// Whether this host key can be used with the negotiated host key algorithm.
    func matchesHostKeyAlgorithm(_ algorithm: Substring) -> Bool {
        if case .rsa = self.backingKey {
            return NIOSSHRSASignatureAlgorithm(identifier: algorithm.utf8) != nil
        }
        return self.keyPrefix.elementsEqual(algorithm.utf8)
    }
}

/// GreyLink: host-key delegates that also want to know which signature algorithm the
/// server used (e.g. to warn about legacy SHA-1 RSA). If the delegate conforms, this
/// method is called instead of `validateHostKey(hostKey:validationCompletePromise:)`.
public protocol NIOSSHClientServerAuthenticationDelegateWithAlgorithm: NIOSSHClientServerAuthenticationDelegate {
    func validateHostKey(hostKey: NIOSSHPublicKey, signatureAlgorithm: String,
                         validationCompletePromise: EventLoopPromise<Void>)
}

extension NIOSSHSignature {
    /// The signature's algorithm identifier, e.g. "ssh-ed25519" or "rsa-sha2-512".
    public var algorithmName: String {
        switch self.backingSignature {
        case .ed25519: return "ssh-ed25519"
        case .ecdsaP256: return "ecdsa-sha2-nistp256"
        case .ecdsaP384: return "ecdsa-sha2-nistp384"
        case .ecdsaP521: return "ecdsa-sha2-nistp521"
        case .rsa(_, let algorithm): return algorithm.rawValue
        }
    }
}

// MARK: - Wire format helpers

extension ByteBuffer {
    /// RSA public key body (after the "ssh-rsa" string): mpint e, mpint n.
    mutating func writeRSAPublicKey(_ key: NIOSSHRSAPublicKey) -> Int {
        var written = 0
        written += self.writePositiveMPInt(key.exponent)
        written += self.writePositiveMPInt(key.modulus)
        return written
    }

    mutating func readRSAPublicKey() throws -> NIOSSHPublicKey? {
        guard let e = self.readSSHString(), let n = self.readSSHString() else { return nil }
        let key = try NIOSSHRSAPublicKey(modulus: Array(n.readableBytesView), exponent: Array(e.readableBytesView))
        return NIOSSHPublicKey(backingKey: .rsa(key))
    }

    /// RSA signature body (after the algorithm string): string signature-blob.
    mutating func readRSASignature(_ algorithm: NIOSSHRSASignatureAlgorithm) -> NIOSSHSignature? {
        guard let blob = self.readSSHString() else { return nil }
        return NIOSSHSignature(backingSignature: .rsa(Array(blob.readableBytesView), algorithm))
    }

    mutating func writeRSASignature(_ bytes: [UInt8], algorithm: NIOSSHRSASignatureAlgorithm) -> Int {
        var written = self.writeSSHString(algorithm.rawValue.utf8)
        written += self.writeSSHString(bytes)
        return written
    }
}

// MARK: - Minimal DER for PKCS#1 RSAPublicKey

enum DER {
    /// SEQUENCE { INTEGER modulus, INTEGER publicExponent }
    static func rsaPublicKey(modulus: [UInt8], exponent: [UInt8]) -> [UInt8] {
        let body = integer(modulus) + integer(exponent)
        return [0x30] + length(body.count) + body
    }

    static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var value = Array(bytes.drop(while: { $0 == 0 }))
        if value.isEmpty { value = [0] }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return [0x02] + length(value.count) + value
    }

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func parseRSAPublicKey(_ der: [UInt8]) throws -> (modulus: [UInt8], exponent: [UInt8]) {
        var outer = DERReader(bytes: der)
        var inner = DERReader(bytes: try outer.element(tag: 0x30))
        let n = try inner.element(tag: 0x02)
        let e = try inner.element(tag: 0x02)
        return (Array(n.drop(while: { $0 == 0 })), Array(e.drop(while: { $0 == 0 })))
    }

    /// PKCS#1 RSAPrivateKey, or PKCS#8 wrapping one.
    static func parseRSAPrivateKey(_ der: [UInt8]) throws -> NIOSSHRSAPrivateKeyComponents {
        var outer = DERReader(bytes: der)
        var seq = DERReader(bytes: try outer.element(tag: 0x30))
        _ = try seq.element(tag: 0x02)                       // version
        if seq.peek == 0x30 {                                // PKCS#8: AlgorithmIdentifier, then OCTET STRING
            _ = try seq.element(tag: 0x30)
            return try parseRSAPrivateKey(try seq.element(tag: 0x04))
        }
        func strip(_ b: [UInt8]) -> [UInt8] { Array(b.drop(while: { $0 == 0 })) }
        let n = try seq.element(tag: 0x02), e = try seq.element(tag: 0x02), d = try seq.element(tag: 0x02)
        let p = try seq.element(tag: 0x02), q = try seq.element(tag: 0x02)
        _ = try seq.element(tag: 0x02)                       // dp
        _ = try seq.element(tag: 0x02)                       // dq
        let qinv = try seq.element(tag: 0x02)
        return NIOSSHRSAPrivateKeyComponents(modulus: strip(n), publicExponent: strip(e), privateExponent: strip(d),
                                             prime1: strip(p), prime2: strip(q), coefficient: strip(qinv))
    }

    struct DERReader {
        var peek: UInt8? { index < bytes.count ? bytes[index] : nil }

        let bytes: [UInt8]
        var index = 0
        mutating func element(tag: UInt8) throws -> [UInt8] {
            guard index < bytes.count, bytes[index] == tag else { throw NIOSSHError.invalidOpenSSHPublicKey(reason: "bad DER integer") }
            index += 1
            guard index < bytes.count else { throw NIOSSHError.invalidOpenSSHPublicKey(reason: "bad DER integer") }
            var len = Int(bytes[index]); index += 1
            if len & 0x80 != 0 {
                let count = len & 0x7F
                guard count > 0, count <= 4, index + count <= bytes.count else { throw NIOSSHError.invalidOpenSSHPublicKey(reason: "bad DER integer") }
                len = 0
                for _ in 0..<count { len = (len << 8) | Int(bytes[index]); index += 1 }
            }
            guard index + len <= bytes.count else { throw NIOSSHError.invalidOpenSSHPublicKey(reason: "bad DER integer") }
            defer { index += len }
            return Array(bytes[index..<(index + len)])
        }
    }
}
