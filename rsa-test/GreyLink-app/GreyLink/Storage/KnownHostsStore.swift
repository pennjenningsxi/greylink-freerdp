// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import CryptoKit

/// Trust-on-first-use store of SSH host keys (like ~/.ssh/known_hosts).
@MainActor
final class KnownHostsStore: ObservableObject {
    struct Entry: Codable, Identifiable, Hashable {
        var id: String { endpoint }
        var endpoint: String      // "host:port"
        var keyLine: String       // "ssh-ed25519 AAAA..."
        var addedAt: Date

        var fingerprint: String { KnownHostsStore.fingerprint(of: keyLine) }
        var keyType: String { String(keyLine.split(separator: " ").first ?? "") }
    }

    enum CheckResult: Equatable {
        case trusted
        case unknown
        case mismatch(previousFingerprint: String)
    }

    @Published private(set) var entries: [Entry] = []
    private let file = JSONFileStore<[Entry]>(filename: "known_hosts.json")

    init() {
        entries = file.load() ?? []
    }

    static func endpoint(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    func check(host: String, port: Int, keyLine: String) -> CheckResult {
        let ep = Self.endpoint(host: host, port: port)
        guard let existing = entries.first(where: { $0.endpoint == ep }) else { return .unknown }
        return existing.keyLine == keyLine ? .trusted : .mismatch(previousFingerprint: existing.fingerprint)
    }

    func trust(host: String, port: Int, keyLine: String) {
        let ep = Self.endpoint(host: host, port: port)
        entries.removeAll { $0.endpoint == ep }
        entries.append(Entry(endpoint: ep, keyLine: keyLine, addedAt: Date()))
        file.save(entries)
    }

    func remove(endpoint: String) {
        entries.removeAll { $0.endpoint == endpoint }
        file.save(entries)
    }

    /// OpenSSH-style SHA256 fingerprint: "SHA256:base64-without-padding".
    nonisolated static func fingerprint(of keyLine: String) -> String {
        let parts = keyLine.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return "unknown" }
        let digest = SHA256.hash(data: blob)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:\(b64)"
    }
}
