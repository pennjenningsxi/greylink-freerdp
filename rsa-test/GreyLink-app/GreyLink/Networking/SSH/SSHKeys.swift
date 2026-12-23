// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import CryptoKit
import NIOSSH

enum SSHKeyError: LocalizedError {
    case unrecognizedFormat
    case encryptedKey
    case unsupportedKeyType(String)
    case malformed
    case rsaTooSmall(Int)

    var errorDescription: String? {
        switch self {
        case .unrecognizedFormat:
            return "Unrecognized private key format. Paste an OpenSSH (BEGIN OPENSSH PRIVATE KEY) key, or a PEM RSA or EC key."
        case .encryptedKey:
            return "This key is protected with a passphrase. Remove it with `ssh-keygen -p -f <keyfile>` or generate a new key in GreyLink."
        case .unsupportedKeyType(let t):
            return "Key type \(t) is not supported. Use an Ed25519, ECDSA or RSA key — you can generate one in GreyLink."
        case .malformed:
            return "The private key appears to be damaged or incomplete."
        case .rsaTooSmall(let bits):
            return "This RSA key is only \(bits) bits. Keys under 2048 bits can be broken and current servers refuse them. Generate a new key in GreyLink (Ed25519, or RSA 3072 for older servers)."
        }
    }
}

/// Parses and generates SSH private keys.
/// Supported: Ed25519, ECDSA P-256 / P-384 / P-521 and RSA (2048 bits or more), in OpenSSH or PEM/PKCS#1/PKCS#8 form.
enum SSHKeys {

    static func parsePrivateKey(_ text: String) throws -> NIOSSHPrivateKey {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.contains("BEGIN OPENSSH PRIVATE KEY") {
            return try parseOpenSSH(trimmed)
        }
        if trimmed.contains("ENCRYPTED") {
            throw SSHKeyError.encryptedKey
        }
        if trimmed.contains("BEGIN RSA PRIVATE KEY") {
            guard let key = try? NIOSSHPrivateKey(rsaPEMRepresentation: trimmed) else { throw SSHKeyError.malformed }
            return try checkedRSA(key)
        }
        if trimmed.contains("BEGIN EC PRIVATE KEY") || trimmed.contains("BEGIN PRIVATE KEY") {
            if let k = try? P256.Signing.PrivateKey(pemRepresentation: trimmed) { return NIOSSHPrivateKey(p256Key: k) }
            if let k = try? P384.Signing.PrivateKey(pemRepresentation: trimmed) { return NIOSSHPrivateKey(p384Key: k) }
            if let k = try? P521.Signing.PrivateKey(pemRepresentation: trimmed) { return NIOSSHPrivateKey(p521Key: k) }
            // PKCS#8 Ed25519: fixed 16-byte prefix followed by the 32-byte seed.
            if let der = pemBody(trimmed), der.count == 48,
               der.prefix(16) == Data([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]) {
                let key = try Curve25519.Signing.PrivateKey(rawRepresentation: der.suffix(32))
                return NIOSSHPrivateKey(ed25519Key: key)
            }
            // PKCS#8 RSA ("BEGIN PRIVATE KEY" from openssl genpkey).
            if let key = try? NIOSSHPrivateKey(rsaPEMRepresentation: trimmed) {
                return try checkedRSA(key)
            }
            throw SSHKeyError.unsupportedKeyType("in this PEM file")
        }
        throw SSHKeyError.unrecognizedFormat
    }

    /// Validates a key and returns its OpenSSH public key line, e.g. for display.
    static func publicKeyLine(forPrivateKey text: String, comment: String = "") -> String? {
        guard let key = try? parsePrivateKey(text) else { return nil }
        let line = String(openSSHPublicKey: key.publicKey)
        return comment.isEmpty ? line : "\(line) \(comment)"
    }

    // MARK: - RSA details

    /// Modulus size of an "ssh-rsa AAAA…" public key line, or nil for other key types.
    static func rsaBits(publicKeyLine line: String) -> Int? {
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "ssh-rsa", let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        var r = SSHReader(Array(blob))
        guard (try? r.readStringUTF8()) == "ssh-rsa", (try? r.readBytes()) != nil,
              let n = try? r.readBytes() else { return nil }
        let digits = n.drop(while: { $0 == 0 })
        guard let top = digits.first else { return nil }
        return (digits.count - 1) * 8 + (8 - top.leadingZeroBitCount)
    }

    /// One-line explanation shown with RSA keys in the key library.
    static func rsaNote(publicKeyLine line: String) -> String? {
        guard let bits = rsaBits(publicKeyLine: line) else { return nil }
        if bits < 2048 { return "RSA \(bits)-bit — too short to be safe." }
        return "RSA \(bits)-bit. Works with older servers. GreyLink signs with SHA-512 and only falls back to SHA-1 (ssh-rsa) if the server requires it — you'll be warned when that happens."
    }

    // MARK: - Generation

    struct GeneratedKey {
        let privateKeyPEM: String   // OpenSSH format, unencrypted
        let publicKeyLine: String   // "ssh-ed25519 AAAA... comment"
    }

    static func generateEd25519(comment: String) -> GeneratedKey {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation
        let seed = key.rawRepresentation

        var pubBlob = SSHBuffer()
        pubBlob.writeString("ssh-ed25519")
        pubBlob.writeData(pub)

        var priv = SSHBuffer()
        let check = UInt32.random(in: .min ... .max)
        priv.writeUInt32(check)
        priv.writeUInt32(check)
        priv.writeString("ssh-ed25519")
        priv.writeData(pub)
        priv.writeData(seed + pub)
        priv.writeString(comment)
        var pad: UInt8 = 1
        while priv.bytes.count % 8 != 0 { priv.bytes.append(pad); pad += 1 }

        var file = SSHBuffer()
        file.bytes.append(contentsOf: Array("openssh-key-v1".utf8) + [0])
        file.writeString("none")
        file.writeString("none")
        file.writeString("")
        file.writeUInt32(1)
        file.writeData(Data(pubBlob.bytes))
        file.writeData(Data(priv.bytes))

        let b64 = Data(file.bytes).base64EncodedString()
        let wrapped = stride(from: 0, to: b64.count, by: 70).map { i -> String in
            let start = b64.index(b64.startIndex, offsetBy: i)
            let end = b64.index(start, offsetBy: min(70, b64.count - i))
            return String(b64[start..<end])
        }.joined(separator: "\n")

        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(wrapped)\n-----END OPENSSH PRIVATE KEY-----\n"
        let pubLine = "ssh-ed25519 \(Data(pubBlob.bytes).base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)")
        return GeneratedKey(privateKeyPEM: pem, publicKeyLine: pubLine)
    }

    // MARK: - OpenSSH container

    private static func parseOpenSSH(_ text: String) throws -> NIOSSHPrivateKey {
        guard let data = pemBody(text) else { throw SSHKeyError.malformed }
        var r = SSHReader(Array(data))
        let magic = Array("openssh-key-v1".utf8) + [0]
        guard r.readRaw(magic.count) == magic else { throw SSHKeyError.malformed }
        let cipher = try r.readStringUTF8()
        let kdf = try r.readStringUTF8()
        _ = try r.readBytes()                 // kdf options
        guard cipher == "none", kdf == "none" else { throw SSHKeyError.encryptedKey }
        let count = try r.readUInt32()
        guard count >= 1 else { throw SSHKeyError.malformed }
        for _ in 0..<count { _ = try r.readBytes() }   // public keys
        var p = SSHReader(try r.readBytes())
        let c1 = try p.readUInt32(), c2 = try p.readUInt32()
        guard c1 == c2 else { throw SSHKeyError.malformed }
        let type = try p.readStringUTF8()

        switch type {
        case "ssh-ed25519":
            _ = try p.readBytes()                     // public
            let secret = try p.readBytes()            // seed(32) + public(32)
            guard secret.count == 64 else { throw SSHKeyError.malformed }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(secret[0..<32]))
            return NIOSSHPrivateKey(ed25519Key: key)
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            _ = try p.readBytes()                     // curve name
            _ = try p.readBytes()                     // public point
            let d = try p.readBytes()                 // private scalar (mpint)
            switch type {
            case "ecdsa-sha2-nistp256":
                return NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: fit(d, 32)))
            case "ecdsa-sha2-nistp384":
                return NIOSSHPrivateKey(p384Key: try P384.Signing.PrivateKey(rawRepresentation: fit(d, 48)))
            default:
                return NIOSSHPrivateKey(p521Key: try P521.Signing.PrivateKey(rawRepresentation: fit(d, 66)))
            }
        case "ssh-rsa":
            // OpenSSH order: n, e, d, iqmp, p, q
            let n = try p.readBytes(), e = try p.readBytes(), d = try p.readBytes()
            _ = try p.readBytes()
            let p1 = try p.readBytes(), q = try p.readBytes()
            guard let key = try? NIOSSHPrivateKey(rsaModulus: n, publicExponent: e, privateExponent: d,
                                                  prime1: p1, prime2: q) else { throw SSHKeyError.malformed }
            return try checkedRSA(key)
        default:
            throw SSHKeyError.unsupportedKeyType(type)
        }
    }

    /// RSA keys under 2048 bits are refused: they are breakable and OpenSSH no longer accepts them.
    private static func checkedRSA(_ key: NIOSSHPrivateKey) throws -> NIOSSHPrivateKey {
        if let bits = key.rsaKeySizeInBits, bits < 2048 { throw SSHKeyError.rsaTooSmall(bits) }
        return key
    }

    /// Normalizes an mpint to a fixed-width big-endian scalar.
    private static func fit(_ bytes: [UInt8], _ length: Int) -> Data {
        var b = bytes
        while b.count > length, b.first == 0 { b.removeFirst() }
        if b.count < length { b = Array(repeating: 0, count: length - b.count) + b }
        return Data(b)
    }

    private static func pemBody(_ text: String) -> Data? {
        let body = text
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.contains(":") }
            .joined()
            .trimmingCharacters(in: .whitespaces)
        return Data(base64Encoded: body)
    }
}

// MARK: - SSH wire-format helpers

private struct SSHBuffer {
    var bytes: [UInt8] = []

    mutating func writeUInt32(_ v: UInt32) {
        bytes.append(contentsOf: [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)])
    }
    mutating func writeData(_ d: Data) {
        writeUInt32(UInt32(d.count)); bytes.append(contentsOf: d)
    }
    mutating func writeString(_ s: String) {
        writeData(Data(s.utf8))
    }
    /// SSH mpint: big-endian, minimal, with a leading zero when the high bit is set.
    mutating func writeMPInt(_ v: [UInt8]) {
        var x = Array(v.drop(while: { $0 == 0 }))
        if let f = x.first, f & 0x80 != 0 { x.insert(0, at: 0) }
        writeData(Data(x))
    }
}

private struct SSHReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func readRaw(_ n: Int) -> [UInt8]? {
        guard offset + n <= bytes.count else { return nil }
        defer { offset += n }
        return Array(bytes[offset..<(offset + n)])
    }
    mutating func readUInt32() throws -> UInt32 {
        guard let b = readRaw(4) else { throw SSHKeyError.malformed }
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }
    mutating func readBytes() throws -> [UInt8] {
        let n = Int(try readUInt32())
        guard let b = readRaw(n) else { throw SSHKeyError.malformed }
        return b
    }
    mutating func readStringUTF8() throws -> String {
        String(decoding: try readBytes(), as: UTF8.self)
    }
}

// MARK: - Key types & generation for the key library

enum SSHKeyType: String, CaseIterable, Identifiable, Codable {
    case ed25519
    case ecdsaP256
    case ecdsaP384
    case rsa3072

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ed25519: return "Ed25519 (recommended)"
        case .ecdsaP256: return "ECDSA P-256"
        case .ecdsaP384: return "ECDSA P-384"
        case .rsa3072: return "RSA 3072 (older servers)"
        }
    }

    /// Shown under the picker when this type is selected.
    var note: String? {
        switch self {
        case .rsa3072:
            return "Only use RSA for servers that don't accept Ed25519 or ECDSA keys. Generating takes a few seconds."
        default:
            return nil
        }
    }

    /// Human-readable name for an OpenSSH key type string such as "ssh-ed25519".
    static func displayName(forOpenSSHType type: String) -> String {
        switch type {
        case "ssh-ed25519": return "Ed25519"
        case "ecdsa-sha2-nistp256": return "ECDSA P-256"
        case "ecdsa-sha2-nistp384": return "ECDSA P-384"
        case "ecdsa-sha2-nistp521": return "ECDSA P-521"
        case "ssh-rsa": return "RSA"
        default: return type
        }
    }
}

extension SSHKeys {
    /// Generates a new key pair in OpenSSH format.
    static func generate(type: SSHKeyType, comment: String) throws -> GeneratedKey {
        switch type {
        case .ed25519:
            return generateEd25519(comment: comment)
        case .ecdsaP256:
            let key = P256.Signing.PrivateKey()
            return ecdsaKey(curve: "nistp256", q: key.publicKey.x963Representation, d: key.rawRepresentation, comment: comment)
        case .ecdsaP384:
            let key = P384.Signing.PrivateKey()
            return ecdsaKey(curve: "nistp384", q: key.publicKey.x963Representation, d: key.rawRepresentation, comment: comment)
        case .rsa3072:
            return try rsaKey(bits: 3072, comment: comment)
        }
    }

    private static func rsaKey(bits: Int, comment: String) throws -> GeneratedKey {
        let key = try NIOSSHPrivateKey(generatingRSAKeyWithBits: bits)
        guard let c = key.rsaComponents else { throw SSHKeyError.malformed }

        var pubBlob = SSHBuffer()
        pubBlob.writeString("ssh-rsa")
        pubBlob.writeMPInt(c.publicExponent)
        pubBlob.writeMPInt(c.modulus)

        var priv = SSHBuffer()
        let check = UInt32.random(in: .min ... .max)
        priv.writeUInt32(check)
        priv.writeUInt32(check)
        priv.writeString("ssh-rsa")
        priv.writeMPInt(c.modulus)
        priv.writeMPInt(c.publicExponent)
        priv.writeMPInt(c.privateExponent)
        priv.writeMPInt(c.coefficient)
        priv.writeMPInt(c.prime1)
        priv.writeMPInt(c.prime2)
        priv.writeString(comment)
        var pad: UInt8 = 1
        while priv.bytes.count % 8 != 0 { priv.bytes.append(pad); pad += 1 }

        var file = SSHBuffer()
        file.bytes.append(contentsOf: Array("openssh-key-v1".utf8) + [0])
        file.writeString("none")
        file.writeString("none")
        file.writeString("")
        file.writeUInt32(1)
        file.writeData(Data(pubBlob.bytes))
        file.writeData(Data(priv.bytes))

        let b64 = Data(file.bytes).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(b64)\n-----END OPENSSH PRIVATE KEY-----\n"
        let pubLine = "ssh-rsa \(Data(pubBlob.bytes).base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)")
        return GeneratedKey(privateKeyPEM: pem, publicKeyLine: pubLine)
    }

    private static func ecdsaKey(curve: String, q: Data, d: Data, comment: String) -> GeneratedKey {
        let keyType = "ecdsa-sha2-\(curve)"

        var pubBlob = SSHBuffer()
        pubBlob.writeString(keyType)
        pubBlob.writeString(curve)
        pubBlob.writeData(q)

        // mpint: big-endian, with a leading zero when the high bit is set.
        var scalar = Array(d)
        while scalar.count > 1, scalar.first == 0, scalar[1] & 0x80 == 0 { scalar.removeFirst() }
        if let first = scalar.first, first & 0x80 != 0 { scalar.insert(0, at: 0) }

        var priv = SSHBuffer()
        let check = UInt32.random(in: .min ... .max)
        priv.writeUInt32(check)
        priv.writeUInt32(check)
        priv.writeString(keyType)
        priv.writeString(curve)
        priv.writeData(q)
        priv.writeData(Data(scalar))
        priv.writeString(comment)
        var pad: UInt8 = 1
        while priv.bytes.count % 8 != 0 { priv.bytes.append(pad); pad += 1 }

        var file = SSHBuffer()
        file.bytes.append(contentsOf: Array("openssh-key-v1".utf8) + [0])
        file.writeString("none")
        file.writeString("none")
        file.writeString("")
        file.writeUInt32(1)
        file.writeData(Data(pubBlob.bytes))
        file.writeData(Data(priv.bytes))

        let b64 = Data(file.bytes).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(b64)\n-----END OPENSSH PRIVATE KEY-----\n"
        let pubLine = "\(keyType) \(Data(pubBlob.bytes).base64EncodedString())" + (comment.isEmpty ? "" : " \(comment)")
        return GeneratedKey(privateKeyPEM: pem, publicKeyLine: pubLine)
    }
}
