// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// A file or folder on this device, shown in the SCP screen's local pane.
struct LocalEntry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?

    var name: String { url.lastPathComponent }

    var asRemoteStyleIcon: String {
        RemoteEntry(name: name, isDirectory: isDirectory).systemImage
    }
}

/// Browses a folder on this device — the user's **Downloads** folder by default
/// (iCloud Drive › Downloads or On My iPhone › Downloads). iOS only lets an app open it
/// after the user picks it in the system folder picker, so GreyLink opens that picker
/// (pointed at Downloads) the first time and remembers the choice with a security-scoped
/// bookmark. GreyLink's private folder is never used. Any other Files folder can be picked too.
@MainActor
final class LocalBrowserModel: ObservableObject {
    @Published private(set) var root: URL
    @Published private(set) var rootName: String
    @Published private(set) var current: URL
    @Published private(set) var entries: [LocalEntry] = []
    @Published var selection = Set<URL>()
    @Published var error: String?
    @Published private(set) var isPickedFolder = false
    /// True once the user has given GreyLink a local folder (normally Downloads).
    var hasFolder: Bool { isPickedFolder }
    /// Set to ask the screen to show the folder picker (pre-pointed at Downloads).
    @Published var requestFolder = false

    private var scopedRoot: URL?
    nonisolated static let bookmarkKey = "scp.localFolderBookmark"

    /// Name of the remembered download folder, for Settings.
    nonisolated static var savedFolderName: String? { restoreBookmark()?.lastPathComponent }

    /// Remembers a folder picked in Files as the default download folder.
    @discardableResult
    nonisolated static func saveBookmark(for url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return false }
        UserDefaults.standard.set(data, forKey: bookmarkKey)
        return true
    }

    nonisolated static func clearBookmark() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }

    nonisolated static var appFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init() {
        // Placeholder until the remembered (or newly picked) Downloads folder is available.
        root = Self.appFolder
        rootName = "Downloads"
        current = Self.appFolder
        if let picked = Self.restoreBookmark(), picked.startAccessingSecurityScopedResource() {
            scopedRoot = picked
            root = picked
            rootName = picked.lastPathComponent
            current = picked
            isPickedFolder = true
            refresh()
        }
    }

    deinit {
        scopedRoot?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Choosing the folder

    /// A folder picked with the Files picker (security-scoped).
    func usePickedFolder(_ url: URL) {
        releaseScope()
        guard url.startAccessingSecurityScopedResource() else {
            error = "GreyLink wasn't given access to that folder. Please choose it again."
            return
        }
        scopedRoot = url
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        root = url
        rootName = url.lastPathComponent
        current = url
        isPickedFolder = true
        refresh()
    }

    private func releaseScope() {
        scopedRoot?.stopAccessingSecurityScopedResource()
        scopedRoot = nil
    }

    nonisolated private static func restoreBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
        return url
    }

    // MARK: - Browsing

    var canGoUp: Bool { current.standardizedFileURL.path != root.standardizedFileURL.path }

    /// (title, url) from the chosen root down to the current folder.
    var breadcrumbs: [(String, URL)] {
        let rootPath = root.standardizedFileURL.path
        let currentPath = current.standardizedFileURL.path
        var crumbs: [(String, URL)] = [(rootName, root)]
        guard currentPath.hasPrefix(rootPath), currentPath != rootPath else { return crumbs }
        var url = root
        for part in currentPath.dropFirst(rootPath.count).split(separator: "/") {
            url = url.appendingPathComponent(String(part), isDirectory: true)
            crumbs.append((String(part), url))
        }
        return crumbs
    }

    func open(_ url: URL) {
        current = url
        selection.removeAll()
        refresh()
    }

    func goUp() {
        guard canGoUp else { return }
        open(current.deletingLastPathComponent())
    }

    func refresh() {
        guard hasFolder else { entries = []; return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: current, includingPropertiesForKeys: keys,
                                                                   options: [.skipsHiddenFiles])
            entries = urls.map { url in
                let v = try? url.resourceValues(forKeys: Set(keys))
                let dir = v?.isDirectory ?? false
                return LocalEntry(url: url, isDirectory: dir, size: dir ? nil : v?.fileSize.map(Int64.init),
                                  modified: v?.contentModificationDate)
            }
            .sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            error = nil
        } catch {
            entries = []
            self.error = error.localizedDescription
        }
        selection = selection.filter { url in entries.contains { $0.url == url } }
    }

    func refreshIfShowing(_ folder: URL) {
        if folder.standardizedFileURL.path == current.standardizedFileURL.path { refresh() }
    }

    func toggle(_ entry: LocalEntry) {
        if selection.contains(entry.url) { selection.remove(entry.url) } else { selection.insert(entry.url) }
    }

    var selectedURLs: [URL] { entries.filter { selection.contains($0.url) }.map(\.url) }

    // MARK: - File management

    func makeFolder(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "_")
        guard !clean.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: current.appendingPathComponent(clean, isDirectory: true),
                                                    withIntermediateDirectories: false)
            refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func rename(_ entry: LocalEntry, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "_")
        guard !clean.isEmpty, clean != entry.name else { return }
        do {
            try FileManager.default.moveItem(at: entry.url, to: entry.url.deletingLastPathComponent().appendingPathComponent(clean))
            refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ items: [LocalEntry]) {
        for item in items {
            do { try FileManager.default.removeItem(at: item.url) } catch { self.error = error.localizedDescription }
        }
        refresh()
    }
}
