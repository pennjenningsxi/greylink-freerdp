// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// A named macro available in every SSH session.
struct GlobalMacro: Identifiable, Codable, Hashable {
    /// Slot 1…5. The id is derived from the slot so the same slot matches across synced devices.
    var slot: Int
    var name: String = ""
    var text: String = ""
    var id: UUID { GlobalMacro.id(forSlot: slot) }

    static func id(forSlot slot: Int) -> UUID {
        UUID(uuidString: String(format: "6C0B0A1E-0000-4000-8000-%012d", slot))!
    }
}

/// The five global macros (Settings › Global Macros). They follow iCloud sync like connections.
@MainActor
final class GlobalMacroStore: ObservableObject {
    static let shared = GlobalMacroStore()
    static let slotCount = 5

    @Published private(set) var macros: [GlobalMacro]

    private let file = JSONFileStore<[GlobalMacro]>(filename: "global_macros.json")
    private let cloud = CloudMirror<GlobalMacro>(kind: "globalmacro")

    init() {
        macros = Self.normalized(file.load() ?? [])
    }

    /// Always exactly five slots, in order.
    private static func normalized(_ saved: [GlobalMacro]) -> [GlobalMacro] {
        (1...slotCount).map { slot in saved.first { $0.slot == slot } ?? GlobalMacro(slot: slot) }
    }

    func update(slot: Int, name: String? = nil, text: String? = nil) {
        guard let i = macros.firstIndex(where: { $0.slot == slot }) else { return }
        if let name { macros[i].name = name }
        if let text { macros[i].text = text }
        persist()
    }

    /// Global macros with text, for the paste menus. Only the name is shown there.
    var definedMacros: [TerminalMacro] {
        macros.filter { !$0.text.isEmpty }.map {
            TerminalMacro(number: $0.slot, text: $0.text, globalName: $0.name)
        }
    }

    private func persist() {
        file.save(macros)
        cloud.push(records())
    }

    private func records() -> [UUID: GlobalMacro] {
        // Empty slots aren't uploaded; an emptied slot is removed from iCloud.
        Dictionary(uniqueKeysWithValues: macros.filter { !$0.name.isEmpty || !$0.text.isEmpty }.map { ($0.id, $0) })
    }

    // MARK: iCloud sync

    func cloudSync() -> CloudSyncResult {
        guard let pull = cloud.pull() else { return .unavailable }
        let merged = CloudMirror<GlobalMacro>.merge(local: records(), pull: pull)
        let updated = Self.normalized(Array(merged.values))
        if updated != macros {
            macros = updated
            file.save(macros)
        }
        if let error = cloud.push(merged) { return .failed(error) }
        return .synced
    }

    func cloudReset() { cloud.reset() }
}
