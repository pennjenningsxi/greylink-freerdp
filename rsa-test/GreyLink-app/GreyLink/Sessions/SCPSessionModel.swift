// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import UniformTypeIdentifiers
import PhotosUI
import SwiftUI

/// A file-transfer session: browse the remote host, upload and download files and
/// folders with SCP, and do simple file management (new folder, rename, delete).
@MainActor
final class SCPSessionModel: SSHSessionModel {

    struct Transfer: Identifiable {
        enum Direction { case upload, download }
        enum State: Equatable { case running, done, failed(String), cancelled }

        let id = UUID()
        let direction: Direction
        let name: String
        let remotePath: String
        var bytes: Int64 = 0
        var total: Int64?
        var files = 0
        var currentName = ""
        var state: State = .running
        var localURL: URL?
        /// Everything a (multi-item) download saved.
        var savedURLs: [URL] = []
        /// Top-level items in this transfer, and which one is in progress (1-based).
        var itemCount = 1
        var currentIndex = 1
        /// Finished transfers stay on screen with their stats until the user closes them.
        var dismissed = false
        /// Every file in the transfer (relative path and size), for the session log.
        var loggedFiles: [LoggedFile] = []
        /// Where downloads were saved (folder name), for the session log.
        var localFolderName = ""
        fileprivate var task: Task<Void, Never>?

        // Speed measurement
        let startedAt = Date()
        var finishedAt: Date?
        /// Smoothed bytes per second.
        var speed: Double = 0
        var lastSampleAt = Date()
        fileprivate var lastSampleBytes: Int64 = 0  // fileprivate keeps the memberwise init usable in this file

        var fraction: Double? {
            guard let total, total > 0 else { return nil }
            return min(1, Double(bytes) / Double(total))
        }
        var isFinished: Bool { state != .running }

        /// Records new progress and updates the smoothed speed (sampled every ¼ s).
        mutating func record(bytes newBytes: Int64, at now: Date = Date()) {
            bytes = newBytes
            let dt = now.timeIntervalSince(lastSampleAt)
            guard dt >= 0.25 else { return }
            let instant = Double(newBytes - lastSampleBytes) / dt
            speed = speed == 0 ? instant : speed * 0.7 + instant * 0.3
            lastSampleAt = now
            lastSampleBytes = newBytes
        }

        var elapsed: TimeInterval { (finishedAt ?? Date()).timeIntervalSince(startedAt) }

        var averageSpeed: Double { elapsed > 0 ? Double(bytes) / elapsed : 0 }

        /// No data for a few seconds while running.
        var isStalled: Bool { state == .running && Date().timeIntervalSince(lastSampleAt) > 3 && bytes > 0 }

        /// Estimated seconds remaining, when the size is known and data is flowing.
        var timeRemaining: TimeInterval? {
            guard state == .running, let total, total > bytes, speed > 1, !isStalled else { return nil }
            return Double(total - bytes) / speed
        }
    }

    struct LoggedFile: Sendable {
        let path: String
        let size: Int64
    }

    /// Asked before an upload would replace files that already exist.
    struct UploadConflict: Identifiable {
        let id = UUID()
        let urls: [URL]
        let existing: [String]
        let cleanup: Bool
    }

    @Published var remotePath: String
    /// Selected remote items (by name) in the current folder.
    @Published var remoteSelection = Set<String>()
    /// The device side of the two-pane screen.
    let local = LocalBrowserModel()
    @Published var entries: [RemoteEntry] = []
    @Published var isListing = false
    @Published var listError: String?
    @Published var transfers: [Transfer] = []
    @Published var conflict: UploadConflict?
    @Published var actionError: String?
    /// Remote path → local copy, for files downloaded in this session.
    @Published private(set) var downloaded: [String: URL] = [:]

    // Presentation requests handled by the view.
    @Published var previewURL: URL?
    @Published var shareURL: URL?
    @Published var exportURL: URL?


    nonisolated static var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static var stagingDirectory: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GreyLinkUploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    override init(connection: Connection, credentials: CredentialStore, knownHosts: KnownHostsStore, connections: ConnectionStore) {
        remotePath = connection.scpRemoteDirectory.isEmpty ? "~" : connection.scpRemoteDirectory
        super.init(connection: connection, credentials: credentials, knownHosts: knownHosts, connections: connections)
    }

    override var logsTransfersOnly: Bool { true }

    override func didAuthenticate(_ client: SSHConnection) async throws {
        logger?.logEvent("SCP session ready")
        Task { await refresh() }
    }

    override func disconnect() {
        for t in transfers where t.state == .running { t.task?.cancel() }
        super.disconnect()
        entries = []
    }

    var activeTransfers: [Transfer] { transfers.filter { $0.state == .running } }

    /// What the live card shows: running transfers plus finished ones not yet closed.
    var visibleTransfers: [Transfer] { transfers.filter { !$0.dismissed } }

    /// Downloads waiting for the user to choose a local folder.
    private var pendingDownloads: [RemoteEntry] = []

    /// Closes the finished transfers shown in the live card (they stay in the Transfers history).
    func dismissFinished() {
        for i in transfers.indices where transfers[i].isFinished { transfers[i].dismissed = true }
    }

    /// Called when the user picks the local folder (first run, or changing it).
    func localFolderChosen(_ url: URL) {
        local.usePickedFolder(url)
        guard local.hasFolder, !pendingDownloads.isEmpty else { return }
        let items = pendingDownloads
        pendingDownloads = []
        download(items, to: local.current)
    }

    /// Combined progress of running transfers, if their sizes are known.
    var overallFraction: Double? {
        let running = activeTransfers
        let totals = running.compactMap(\.total)
        guard !running.isEmpty, totals.count == running.count else { return nil }
        let total = totals.reduce(0, +)
        guard total > 0 else { return nil }
        return Double(running.reduce(0) { $0 + $1.bytes }) / Double(total)
    }

    func remotePath(for entry: RemoteEntry) -> String { join(remotePath, entry.name) }

    // MARK: - Browsing

    func refresh() async { await open(remotePath) }

    func open(_ path: String) async {
        guard let ssh else { return }
        if path != remotePath { remoteSelection.removeAll() }
        isListing = true
        listError = nil
        logger?.logInput(Array("ls \(path)\n".utf8))
        do {
            let result = try await ssh.listDirectory(path)
            remotePath = result.path
            entries = result.entries
            remoteSelection = remoteSelection.filter { name in result.entries.contains { $0.name == name } }
            logger?.logOutput(Array((result.entries.map { $0.isDirectory ? $0.name + "/" : $0.name }
                .joined(separator: "\n") + "\n").utf8))
        } catch {
            listError = error.localizedDescription
            logger?.logEvent("Listing failed: \(error.localizedDescription)")
        }
        isListing = false
    }

    /// Folders open; symlinks open if they point at a folder, otherwise download.
    func activate(_ entry: RemoteEntry) async {
        if entry.isDirectory {
            await open(remotePath(for: entry))
        } else if entry.isSymlink, let ssh, (try? await ssh.listDirectory(remotePath(for: entry))) != nil {
            await open(remotePath(for: entry))
        } else {
            download([entry])
        }
    }

    func goUp() async {
        guard remotePath != "/" else { return }
        var parts = remotePath.split(separator: "/").map(String.init)
        if !parts.isEmpty { parts.removeLast() }
        await open("/" + parts.joined(separator: "/"))
    }

    /// Path segments for the breadcrumb bar: (title, absolute path).
    var breadcrumbs: [(String, String)] {
        let parts = remotePath.split(separator: "/").map(String.init)
        var result: [(String, String)] = [("/", "/")]
        var path = ""
        for part in parts {
            path += "/" + part
            result.append((part, path))
        }
        return result
    }

    func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    // MARK: - Upload

    /// Uploads files or folders into the current folder, asking first if any would be replaced.
    /// `cleanup` deletes the local copies afterwards (temporary files from Photos or drops).
    func upload(_ urls: [URL], cleanup: Bool = false) {
        guard !urls.isEmpty else { return }
        let names = Set(entries.map(\.name))
        let clashes = urls.map(\.lastPathComponent).filter { names.contains($0) }
        if clashes.isEmpty {
            startUpload(urls, renamed: nil, cleanup: cleanup)
        } else {
            conflict = UploadConflict(urls: urls, existing: clashes, cleanup: cleanup)
        }
    }

    enum ConflictChoice { case replace, keepBoth, skip }

    func resolveConflict(_ choice: ConflictChoice) {
        guard let c = conflict else { return }
        conflict = nil
        let existing = Set(entries.map(\.name))
        switch choice {
        case .replace:
            startUpload(c.urls, renamed: nil, cleanup: c.cleanup)
        case .keepBoth:
            var taken = existing
            let names = c.urls.map { url -> String in
                let name = Self.uniqueName(url.lastPathComponent, avoiding: taken)
                taken.insert(name)
                return name
            }
            startUpload(c.urls, renamed: names, cleanup: c.cleanup)
        case .skip:
            let keep = c.urls.filter { !existing.contains($0.lastPathComponent) }
            if c.cleanup { c.urls.filter { existing.contains($0.lastPathComponent) }.forEach { try? FileManager.default.removeItem(at: $0) } }
            if !keep.isEmpty { startUpload(keep, renamed: nil, cleanup: c.cleanup) }
        }
    }

    private static func uniqueName(_ name: String, avoiding taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    private func startUpload(_ urls: [URL], renamed: [String]?, cleanup: Bool) {
        guard let ssh else { return }
        let destination = remotePath
        let displayName = urls.count == 1 ? (renamed?.first ?? urls[0].lastPathComponent) : "\(urls.count) items"
        var transfer = Transfer(direction: .upload, name: displayName, remotePath: destination)
        transfer.itemCount = urls.count
        transfer.loggedFiles = Self.fileList(urls, names: renamed)
        let id = transfer.id
        logger?.logEvent("UPLOAD \(urls.map(\.lastPathComponent).joined(separator: ", ")) -> \(destination)")

        transfer.task = Task { [weak self] in
            let scoped = urls.map { $0.startAccessingSecurityScopedResource() }
            defer {
                for (url, ok) in zip(urls, scoped) where ok { url.stopAccessingSecurityScopedResource() }
                if cleanup { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
            }
            do {
                try await SCPClient(connection: ssh).upload(urls, names: renamed, to: destination) { p in
                    Task { @MainActor in self?.update(id) { $0.record(bytes: p.bytes); $0.total = p.total; $0.files = p.files; $0.currentName = p.currentName; $0.currentIndex = min(urls.count, p.files + 1) } }
                }
                await self?.finish(id, state: .done)
                await self?.refreshIfShowing(destination)
            } catch {
                await self?.finish(id, state: Task.isCancelled ? .cancelled : .failed(error.localizedDescription))
            }
        }
        transfers.insert(transfer, at: 0)
    }

    /// Uploads what's selected in the local pane into the current remote folder.
    func uploadLocalSelection() {
        let urls = local.selectedURLs
        guard !urls.isEmpty else { return }
        local.selection.removeAll()
        upload(urls)
    }

    /// Downloads what's selected in the remote pane into the local pane's folder.
    func downloadRemoteSelection() {
        let items = selectedRemoteEntries
        guard !items.isEmpty else { return }
        remoteSelection.removeAll()
        download(items)   // asks for the Downloads folder first if needed
    }

    /// Uploads photos and videos picked from the Photos library.
    func uploadPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        let stamp = Self.timestamp()
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let type = item.supportedContentTypes.first
            let ext = type?.preferredFilenameExtension ?? "jpg"
            let prefix = (type?.conforms(to: .movie) ?? false) ? "VID" : "IMG"
            let name = items.count == 1 ? "\(prefix)_\(stamp).\(ext)" : "\(prefix)_\(stamp)_\(index + 1).\(ext)"
            let url = Self.stagingDirectory.appendingPathComponent(name)
            if (try? data.write(to: url)) != nil { urls.append(url) }
        }
        if urls.isEmpty {
            actionError = "Couldn't read the selected photos."
        } else {
            upload(urls, cleanup: true)
        }
    }

    /// Files dropped onto the browser (drag and drop from Files or other apps).
    func uploadDropped(_ providers: [NSItemProvider]) -> Bool {
        let usable = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.data.identifier) || $0.hasItemConformingToTypeIdentifier(UTType.folder.identifier) }
        guard !usable.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for provider in usable {
                if let url = await Self.copyDropped(provider) { urls.append(url) }
            }
            if !urls.isEmpty { upload(urls, cleanup: true) }
        }
        return true
    }

    nonisolated private static func copyDropped(_ provider: NSItemProvider) async -> URL? {
        let type = provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) ? UTType.folder : UTType.data
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { continuation.resume(returning: nil); return }
                // The provided file is deleted when this handler returns, so copy it now.
                let folder = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = provider.suggestedName.map { n in
                    url.pathExtension.isEmpty || n.hasSuffix(".\(url.pathExtension)") ? n : "\(n).\(url.pathExtension)"
                } ?? url.lastPathComponent
                let destination = folder.appendingPathComponent(name)
                do {
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    // MARK: - Download

    enum AfterDownload { case nothing, preview, share, saveToFiles }

    func toggleRemote(_ entry: RemoteEntry) {
        if remoteSelection.contains(entry.id) { remoteSelection.remove(entry.id) } else { remoteSelection.insert(entry.id) }
    }

    var selectedRemoteEntries: [RemoteEntry] { entries.filter { remoteSelection.contains($0.id) } }

    /// Temporary place for files fetched only to open, share or export them.
    nonisolated static var previewDirectory: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GreyLinkPreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Downloads files and folders into `folder` (default: the folder open in the local pane).
    /// Several items run as one transfer, one after another, with combined progress.
    func download(_ items: [RemoteEntry], to folder: URL? = nil, then action: AfterDownload = .nothing) {
        guard let ssh, !items.isEmpty else { return }
        if folder == nil && action == .nothing && !local.hasFolder {
            // No Downloads folder chosen yet: ask, then continue.
            pendingDownloads = items
            local.requestFolder = true
            return
        }
        let destination = folder ?? (action == .nothing ? local.current : Self.previewDirectory)
        let paths = items.map { remotePath(for: $0) }
        let sizes = items.map { $0.isDirectory ? nil : $0.size }
        let total: Int64? = sizes.contains { $0 == nil } ? nil : sizes.compactMap { $0 }.reduce(0, +)
        var transfer = Transfer(direction: .download,
                                name: items.count == 1 ? items[0].name : "\(items.count) items",
                                remotePath: items.count == 1 ? paths[0] : remotePath,
                                total: total)
        transfer.itemCount = items.count
        transfer.localFolderName = destination.lastPathComponent
        let id = transfer.id
        logger?.logEvent("DOWNLOAD \(paths.joined(separator: ", ")) -> \(destination.lastPathComponent)")

        transfer.task = Task { [weak self] in
            var offset: Int64 = 0
            var filesDone = 0
            var saved: [URL] = []
            do {
                for (index, entry) in items.enumerated() {
                    try Task.checkCancellation()
                    let base = offset, done = filesDone, number = index + 1
                    self?.update(id) { $0.currentIndex = number; $0.currentName = entry.name }
                    let url = try await SCPClient(connection: ssh).download(
                        remotePath: paths[index], to: destination,
                        progress: { p in
                            Task { @MainActor in
                                self?.update(id) {
                                    $0.record(bytes: base + p.bytes)
                                    if total == nil, items.count == 1 { $0.total = p.total }
                                    $0.files = done + p.files
                                    $0.currentName = p.currentName
                                }
                            }
                        },
                        knownSize: entry.isDirectory ? nil : entry.size)
                    offset += SCPClient.localSize(url)
                    filesDone += Self.fileCount(url)
                    saved.append(url)
                    self?.downloaded[paths[index]] = url
                    self?.update(id) { $0.files = filesDone; $0.record(bytes: offset) }
                }
                self?.finishDownload(id, saved: saved, then: items.count == 1 ? action : .nothing)
            } catch {
                if !saved.isEmpty {
                    let files = Self.fileList(saved, names: nil)
                    self?.update(id) { $0.savedURLs = saved; $0.loggedFiles = files }
                }
                self?.finish(id, state: Task.isCancelled ? .cancelled : .failed(error.localizedDescription))
                self?.local.refreshIfShowing(destination)
            }
        }
        transfers.insert(transfer, at: 0)
    }

    nonisolated private static func fileCount(_ url: URL) -> Int {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        guard isDir.boolValue else { return 1 }
        var n = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])
        while let child = e?.nextObject() as? URL {
            if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { n += 1 }
        }
        return n
    }

    private func finishDownload(_ id: UUID, saved: [URL], then action: AfterDownload) {
        let files = Self.fileList(saved, names: nil)
        update(id) { $0.savedURLs = saved; $0.localURL = saved.count == 1 ? saved[0] : nil; $0.loggedFiles = files }
        finish(id, state: .done)
        if let folder = saved.first?.deletingLastPathComponent() { local.refreshIfShowing(folder) }
        guard saved.count == 1 else { return }
        switch action {
        case .nothing: break
        case .preview: previewURL = saved[0]
        case .share: shareURL = saved[0]
        case .saveToFiles: exportURL = saved[0]
        }
    }

    /// Opens, shares or exports an already-downloaded file, downloading it first if needed.
    func perform(_ action: AfterDownload, on entry: RemoteEntry) {
        if let local = downloaded[remotePath(for: entry)], FileManager.default.fileExists(atPath: local.path) {
            switch action {
            case .nothing: break
            case .preview: previewURL = local
            case .share: shareURL = local
            case .saveToFiles: exportURL = local
            }
        } else {
            download([entry], then: action)
        }
    }

    // MARK: - Transfers

    func cancel(_ id: UUID) {
        guard let t = transfers.first(where: { $0.id == id }), t.state == .running else { return }
        t.task?.cancel()
        update(id) { $0.state = .cancelled; $0.finishedAt = Date(); $0.dismissed = true }
        if let cancelled = transfers.first(where: { $0.id == id }) { logTransferRecord(cancelled) }
    }

    func cancelAll() { activeTransfers.forEach { cancel($0.id) } }

    func clearFinished() { transfers.removeAll { $0.isFinished } }

    private func update(_ id: UUID, _ change: (inout Transfer) -> Void) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        change(&transfers[i])
    }

    private func finish(_ id: UUID, state: Transfer.State) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        if transfers[i].state == .cancelled { return }
        transfers[i].state = state
        transfers[i].finishedAt = Date()
        if state == .done, let total = transfers[i].total { transfers[i].bytes = total }
        logTransferRecord(transfers[i])
    }

    /// Writes one transfer to the session log:
    ///
    ///     [12:40:16] DOWNLOAD  3 items · 48.2 MB · 5 files · 15s · 3.2 MB/s avg
    ///                From /var/www/site → Downloads
    ///                report.pdf  12.0 MB
    ///                images/logo.png  1.1 MB
    private func logTransferRecord(_ t: Transfer) {
        guard let logger else { return }
        let kind = t.direction == .upload ? "UPLOAD" : "DOWNLOAD"
        let outcome: String
        switch t.state {
        case .done: outcome = kind
        case .failed: outcome = "\(kind) FAILED"
        case .cancelled: outcome = "\(kind) CANCELLED"
        case .running: return
        }
        let fileCount = t.loggedFiles.isEmpty ? t.files : t.loggedFiles.count
        var stats = [t.itemCount > 1 ? "\(t.itemCount) items" : t.name, Self.format(bytes: t.bytes)]
        if fileCount > 0 { stats.append("\(fileCount) file\(fileCount == 1 ? "" : "s")") }
        stats.append(Self.format(duration: t.elapsed))
        if t.bytes > 0 { stats.append("\(Self.format(speed: t.averageSpeed)) avg") }

        var details: [String] = []
        if case .failed(let message) = t.state { details.append("Error: \(message)") }
        details.append(t.direction == .upload
                       ? "From this device → \(t.remotePath)"
                       : "From \(t.remotePath) → \(t.localFolderName.isEmpty ? "this device" : t.localFolderName)")
        details += t.loggedFiles.map { "\($0.path)  \(Self.format(bytes: $0.size))" }
        logger.logTransfer("\(outcome)  " + stats.joined(separator: " · "), details: details)
    }

    /// Every regular file under the given items, as paths relative to each item's parent
    /// (so a folder appears as "folder/file"), with sizes. `names` renames top-level items.
    nonisolated static func fileList(_ urls: [URL], names: [String]?) -> [LoggedFile] {
        var result: [LoggedFile] = []
        for (index, url) in urls.enumerated() {
            let top = (names.flatMap { index < $0.count ? $0[index] : nil }) ?? url.lastPathComponent
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                result.append(LoggedFile(path: top, size: SCPClient.localSize(url)))
                continue
            }
            let base = url.standardizedFileURL.path
            let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                   options: [.skipsHiddenFiles])
            while let child = e?.nextObject() as? URL {
                let v = try? child.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard v?.isRegularFile == true else { continue }
                let relative = String(child.standardizedFileURL.path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                result.append(LoggedFile(path: "\(top)/\(relative)", size: Int64(v?.fileSize ?? 0)))
            }
        }
        return result
    }

    private func refreshIfShowing(_ path: String) async {
        if path == remotePath { await refresh() }
    }

    // MARK: - Remote file management

    func makeFolder(named name: String) async {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "_")
        guard let ssh, !clean.isEmpty else { return }
        do {
            try await ssh.makeDirectory(join(remotePath, clean))
            logger?.logEvent("Created folder \(join(remotePath, clean))")
            await refresh()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func rename(_ entry: RemoteEntry, to newName: String) async {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "_")
        guard let ssh, !clean.isEmpty, clean != entry.name else { return }
        do {
            try await ssh.move(remotePath(for: entry), to: join(remotePath, clean))
            logger?.logEvent("Renamed \(remotePath(for: entry)) -> \(clean)")
            await refresh()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func delete(_ items: [RemoteEntry]) async {
        guard let ssh else { return }
        for entry in items {
            do {
                try await ssh.remove(remotePath(for: entry), recursive: entry.isDirectory)
                logger?.logEvent("Deleted \(remotePath(for: entry))")
            } catch {
                actionError = "\(entry.name): \(error.localizedDescription)"
            }
        }
        await refresh()
    }

    nonisolated static func format(bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    nonisolated static func format(speed: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, speed)), countStyle: .file) + "/s"
    }

    /// "8s", "1m 12s", "1h 4m"
    nonisolated static func format(duration: TimeInterval) -> String {
        let s = max(0, Int(duration.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }

    // MARK: Combined progress of running transfers

    var visibleBytes: Int64 { visibleTransfers.reduce(0) { $0 + $1.bytes } }
    var visibleFiles: Int { visibleTransfers.reduce(0) { $0 + max($1.files, $1.state == .done ? 1 : 0) } }
    var visibleElapsed: TimeInterval {
        guard let start = visibleTransfers.map(\.startedAt).min() else { return 0 }
        let end = visibleTransfers.compactMap(\.finishedAt).max() ?? Date()
        return end.timeIntervalSince(start)
    }

    var overallBytes: Int64 { activeTransfers.reduce(0) { $0 + $1.bytes } }
    var overallTotal: Int64? {
        let running = activeTransfers
        let totals = running.compactMap(\.total)
        return totals.count == running.count && !running.isEmpty ? totals.reduce(0, +) : nil
    }
    var overallSpeed: Double { activeTransfers.filter { !$0.isStalled }.reduce(0) { $0 + $1.speed } }
    var overallTimeRemaining: TimeInterval? {
        guard let total = overallTotal, total > overallBytes, overallSpeed > 1 else { return nil }
        return Double(total - overallBytes) / overallSpeed
    }
}
