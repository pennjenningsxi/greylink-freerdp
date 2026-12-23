// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import Security

// MARK: - iCloud Keychain storage

/// Records that sync between the user's devices through iCloud Keychain.
///
/// Items are written with `kSecAttrSynchronizable`, so iCloud Keychain carries them to every device
/// signed in to the same Apple Account with iCloud Keychain on. iCloud Keychain is end-to-end
/// encrypted: Apple can't read the items, and GreyLink has no server of its own.
/// The synced copies live under their own service name; the device-only items GreyLink uses
/// when sync is off (`KeychainService`) are never synchronized.
enum CloudKeychain {
    static let service = "com.greyxi.GreyLink.sync"

    static func put(_ data: Data, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // Synced items can't be "this device only"; they're still unreadable while the device is locked.
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attributes) { $1 }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unexpectedStatus(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    /// Every synced item whose account starts with `prefix`, or nil if the keychain can't be read
    /// right now (for example while the device is locked). An empty dictionary means "none".
    static func list(prefix: String) -> [String: Data]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return nil }
        var out: [String: Data] = [:]
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, account.hasPrefix(prefix),
                  let data = item[kSecValueData as String] as? Data else { continue }
            out[account] = data
        }
        return out
    }

    static func remove(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Deletes every GreyLink item from iCloud Keychain (on all devices).
    static func removeAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Mirror of one kind of record

/// Keeps one store's records in step with iCloud Keychain.
///
/// `known` (saved on this device) is the set of records this device has seen in iCloud. A record
/// that was known but has disappeared from iCloud was deleted on another device, so it is deleted
/// here too. A local record that iCloud has never had is new on this device, so it is uploaded.
@MainActor
final class CloudMirror<Record: Codable> {
    struct Pull {
        var records: [UUID: Record]
        var deletedElsewhere: Set<UUID>
    }

    let kind: String
    private var synced: [String: Data] = [:]      // what iCloud held after the last pull / push
    private var pulledOnce = false
    private let knownKey: String

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys           // stable bytes, so unchanged records aren't rewritten
        return e
    }

    init(kind: String) {
        self.kind = kind
        self.knownKey = "cloudSync.known.\(kind)"
    }

    private var known: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: knownKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: knownKey) }
    }

    private func account(_ id: UUID) -> String { "\(kind).\(id.uuidString)" }
    private func id(fromAccount a: String) -> UUID? { UUID(uuidString: String(a.dropFirst(kind.count + 1))) }

    /// Reads this kind's records from iCloud Keychain. Nil if the keychain can't be read now.
    func pull() -> Pull? {
        guard CloudSync.isEnabled, let items = CloudKeychain.list(prefix: kind + ".") else { return nil }
        var records: [UUID: Record] = [:]
        for (a, data) in items {
            guard let id = id(fromAccount: a), let r = try? JSONDecoder().decode(Record.self, from: data) else { continue }
            records[id] = r
        }
        let gone = known.subtracting(items.keys).compactMap { id(fromAccount: $0) }
        synced = items
        known = Set(items.keys)
        pulledOnce = true
        return Pull(records: records, deletedElsewhere: Set(gone))
    }

    /// Uploads records that changed since iCloud last saw them and deletes ones removed here.
    /// Returns the first error, if any upload failed.
    @discardableResult
    func push(_ records: [UUID: Record]) -> Error? {
        // Never push before the first pull: an empty starting point would look like
        // "everything is new" and bring back records deleted on other devices.
        guard CloudSync.isEnabled, pulledOnce else { return nil }
        var firstError: Error?
        var next: [String: Data] = [:]
        for (id, record) in records {
            guard let data = try? Self.encoder.encode(record) else { continue }
            let a = account(id)
            if synced[a] == data { next[a] = data; continue }
            do {
                try CloudKeychain.put(data, account: a)
                next[a] = data
            } catch {
                firstError = firstError ?? error
                if let old = synced[a] { next[a] = old }   // iCloud still has the previous version
            }
        }
        for a in synced.keys where next[a] == nil {
            CloudKeychain.remove(account: a)                // deleted on this device
        }
        synced = next
        known = Set(next.keys)
        return firstError
    }

    /// Forget sync state on this device (sync turned off).
    func reset() {
        synced = [:]
        pulledOnce = false
        UserDefaults.standard.removeObject(forKey: knownKey)
    }

    /// Merges iCloud's records into the local ones: deletions from other devices are applied,
    /// iCloud's copy wins for records that exist in both, and local-only records are kept.
    static func merge(local: [UUID: Record], pull: Pull) -> [UUID: Record] {
        var merged = local
        for id in pull.deletedElsewhere { merged[id] = nil }
        for (id, record) in pull.records { merged[id] = record }
        return merged
    }
}

// MARK: - Coordinator

/// The "Sync with iCloud" switch: turns syncing on and off and refreshes the stores
/// when the app comes forward and every 30 seconds while it's open.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()

    nonisolated static var isEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.cloudSync) }

    @Published private(set) var enabled = CloudSync.isEnabled
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?

    private weak var connections: ConnectionStore?
    private weak var credentials: CredentialStore?
    private weak var keys: SSHKeyStore?
    private var timer: Timer?

    func attach(connections: ConnectionStore, credentials: CredentialStore, keys: SSHKeyStore) {
        self.connections = connections
        self.credentials = credentials
        self.keys = keys
        if enabled { syncNow() }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        UserDefaults.standard.set(on, forKey: SettingsKey.cloudSync)
        enabled = on
        if on {
            syncNow()
        } else {
            connections?.cloudReset()
            credentials?.cloudReset()
            keys?.cloudReset()
            GlobalMacroStore.shared.cloudReset()
            stopTimer()
            lastSync = nil
            lastError = nil
        }
    }

    /// Pulls every store from iCloud Keychain and uploads anything new on this device.
    func syncNow() {
        guard enabled, let connections, let credentials, let keys else { return }
        let globals = GlobalMacroStore.shared
        var errors: [String] = []
        // Keys first, then logins (which point at keys), then connections (which point at both).
        for result in [keys.cloudSync(), credentials.cloudSync(), connections.cloudSync(), globals.cloudSync()] {
            switch result {
            case .synced: break
            case .unavailable: errors.append("iCloud Keychain can't be read right now (is the device locked?).")
            case .failed(let e): errors.append(e.localizedDescription)
            }
        }
        lastError = errors.first
        if errors.isEmpty { lastSync = Date() }
        startTimer()
    }

    func appBecameActive() { if enabled { syncNow() } }
    func appWentToBackground() { stopTimer() }

    /// Removes every GreyLink item from iCloud Keychain, on all devices. Local copies stay.
    func deleteFromICloud() {
        setEnabled(false)
        CloudKeychain.removeAll()
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in CloudSync.shared.syncNow() }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

enum CloudSyncResult {
    case synced
    case unavailable
    case failed(Error)
}

/// Applies merged records to a store's array: keeps the current order, appends new records at the end.
func orderedMerge<T: Identifiable>(_ current: [T], _ merged: [UUID: T]) -> [T] where T.ID == UUID {
    var out = current.compactMap { merged[$0.id] }
    let present = Set(out.map(\.id))
    out += merged.values.filter { !present.contains($0.id) }.sorted { $0.id.uuidString < $1.id.uuidString }
    return out
}
