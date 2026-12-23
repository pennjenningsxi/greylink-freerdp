// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

enum SCPError: LocalizedError {
    case remote(String)
    case protocolError(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .remote(let m): return m
        case .protocolError(let m): return "SCP protocol error: \(m)"
        case .cancelled: return "Cancelled."
        }
    }
}

/// Progress of a transfer. `total` is nil when it isn't known in advance
/// (downloading a folder).
struct SCPProgress: Sendable {
    var bytes: Int64
    var total: Int64?
    var files: Int
    var currentName: String
}

/// Classic SCP (RCP-over-SSH) using `scp -t` / `scp -f` on the server.
/// Files and whole folders (recursive) in both directions.
struct SCPClient {
    let connection: SSHConnection
    static let chunkSize = 32 * 1024

    // MARK: - Upload

    /// Uploads local files and/or folders into `remoteDirectory`.
    /// `names` optionally renames each top-level item on the server.
    func upload(_ items: [URL],
                names: [String]? = nil,
                to remoteDirectory: String,
                progress: @escaping @Sendable (SCPProgress) -> Void) async throws {
        let total = items.reduce(Int64(0)) { $0 + Self.localSize($1) }
        let exec = try await connection.openExec("scp -r -t -- \(ShellQuote.path(remoteDirectory))")
        try await withTaskCancellationHandler {
            defer { exec.close() }
            try await expectAck(exec)
            var state = SCPProgress(bytes: 0, total: total, files: 0, currentName: "")
            for (index, url) in items.enumerated() {
                let name = names?[safe: index] ?? url.lastPathComponent
                try await send(url, as: name, exec: exec, state: &state, progress: progress)
            }
            try await exec.sendEOF()
            _ = await exec.waitForExit()
        } onCancel: {
            exec.close()
        }
    }

    private func send(_ url: URL, as name: String, exec: SSHExecChannel,
                      state: inout SCPProgress, progress: @escaping @Sendable (SCPProgress) -> Void) async throws {
        try Task.checkCancellation()
        let safeName = name.replacingOccurrences(of: "\n", with: "_").replacingOccurrences(of: "/", with: "_")
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)

        if isDir.boolValue {
            try await exec.write(Array("D0755 0 \(safeName)\n".utf8))
            try await expectAck(exec)
            let children = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try await send(child, as: child.lastPathComponent, exec: exec, state: &state, progress: progress)
            }
            try await exec.write(Array("E\n".utf8))
            try await expectAck(exec)
            return
        }

        let size = Self.localSize(url)
        state.currentName = safeName
        try await exec.write(Array("C0644 \(size) \(safeName)\n".utf8))
        try await expectAck(exec)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sent: Int64 = 0
        while sent < size {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty else { break }
            try await exec.write(Array(chunk))
            sent += Int64(chunk.count)
            state.bytes += Int64(chunk.count)
            progress(state)
        }
        guard sent == size else { throw SCPError.protocolError("\(safeName) changed size during upload.") }
        try await exec.write([0])
        try await expectAck(exec)
        state.files += 1
        progress(state)
    }

    // MARK: - Download

    /// Downloads a remote file or folder (recursively) into `localDirectory`.
    /// Returns the top-level item that was created.
    func download(remotePath: String,
                  to localDirectory: URL,
                  progress: @escaping @Sendable (SCPProgress) -> Void,
                  knownSize: Int64? = nil) async throws -> URL {
        let exec = try await connection.openExec("scp -r -f -- \(ShellQuote.path(remotePath))")
        return try await withTaskCancellationHandler {
            defer { exec.close() }
            try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: true)
            var stack: [URL] = [localDirectory]
            var topLevel: URL?
            var state = SCPProgress(bytes: 0, total: knownSize, files: 0, currentName: "")
            var lastWarning: String?

            try await exec.write([0])
            recordLoop: while true {
                try Task.checkCancellation()
                let first = await exec.read(upTo: 1)
                guard let code = first.first else { break recordLoop }   // server finished
                switch code {
                case UInt8(ascii: "C"):
                    let (size, name) = try parseHeader(try await exec.readLine(), kind: "file")
                    let dir = stack.last!
                    let destination = stack.count == 1 ? uniqueURL(in: dir, name: name) : dir.appendingPathComponent(name)
                    if topLevel == nil { topLevel = destination }
                    if state.total == nil && stack.count == 1 { state.total = size }
                    state.currentName = name
                    try await exec.write([0])
                    try await receiveFile(size: size, to: destination, exec: exec, state: &state, progress: progress)
                    try await expectAck(exec)
                    try await exec.write([0])
                    state.files += 1
                    progress(state)
                case UInt8(ascii: "D"):
                    let (_, name) = try parseHeader(try await exec.readLine(), kind: "folder")
                    let parent = stack.last!
                    let folder = stack.count == 1 ? uniqueURL(in: parent, name: name) : parent.appendingPathComponent(name)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    if topLevel == nil { topLevel = folder }
                    stack.append(folder)
                    try await exec.write([0])
                case UInt8(ascii: "E"):
                    _ = try await exec.readLine()
                    if stack.count > 1 { stack.removeLast() }
                    try await exec.write([0])
                case UInt8(ascii: "T"):
                    _ = try await exec.readLine()      // timestamps (only sent with -p)
                    try await exec.write([0])
                case 0x01:
                    lastWarning = try await exec.readLine()   // non-fatal, e.g. one unreadable file
                case 0x02:
                    throw SCPError.remote(try await exec.readLine())
                default:
                    throw SCPError.protocolError("Unexpected response from the server.")
                }
            }
            guard let topLevel else {
                throw SCPError.remote(lastWarning ?? exec.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                                        .nonEmpty ?? "Nothing was downloaded.")
            }
            return topLevel
        } onCancel: {
            exec.close()
        }
    }

    private func receiveFile(size: Int64, to destination: URL, exec: SSHExecChannel,
                             state: inout SCPProgress, progress: @escaping @Sendable (SCPProgress) -> Void) async throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        var received: Int64 = 0
        do {
            while received < size {
                try Task.checkCancellation()
                let want = Int(min(Int64(Self.chunkSize), size - received))
                let chunk = await exec.read(upTo: want)
                if chunk.isEmpty { throw SSHError.connectionClosed }
                out.write(Data(chunk))
                received += Int64(chunk.count)
                state.bytes += Int64(chunk.count)
                progress(state)
            }
            try out.close()
        } catch {
            try? out.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    // MARK: - Helpers

    /// "0644 1234 name" → (1234, "name")
    private func parseHeader(_ line: String, kind: String) throws -> (Int64, String) {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let size = Int64(parts[1]), !parts[2].isEmpty else {
            throw SCPError.protocolError("Bad \(kind) header: \(line)")
        }
        let name = String(parts[2]).replacingOccurrences(of: "/", with: "_")
        guard name != "..", name != "." else { throw SCPError.protocolError("Refusing unsafe name \(name)") }
        return (size, name)
    }

    private func expectAck(_ exec: SSHExecChannel) async throws {
        let code = try await exec.readByte()
        switch code {
        case 0: return
        case 1, 2: throw SCPError.remote(try await exec.readLine())
        default: throw SCPError.protocolError("Unexpected acknowledgement \(code).")
        }
    }

    private func uniqueURL(in directory: URL, name: String) -> URL {
        var url = directory.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    /// Size of a file, or the total size of a folder's files.
    static func localSize(_ url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                               options: [.skipsHiddenFiles])
        while let child = e?.nextObject() as? URL {
            let v = try? child.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Quoting for remote POSIX shells.
enum ShellQuote {
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Quotes a path but keeps a leading `~` / `~/` unquoted so the shell expands it.
    static func path(_ p: String) -> String {
        let trimmed = p.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == "~" { return "~" }
        if trimmed.hasPrefix("~/") {
            let rest = String(trimmed.dropFirst(2))
            return rest.isEmpty ? "~/" : "~/" + quote(rest)
        }
        return quote(trimmed)
    }
}

// MARK: - Remote file listing and management

/// One entry in a remote directory listing.
struct RemoteEntry: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let isDirectory: Bool
    var isSymlink: Bool = false
    var size: Int64?
    var modified: String?

    var systemImage: String {
        if isDirectory { return "folder.fill" }
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "gif", "tiff", "bmp", "webp": return "photo"
        case "mp4", "mov", "m4v", "avi", "mkv": return "film"
        case "mp3", "m4a", "wav", "aac", "flac": return "music.note"
        case "pdf": return "doc.richtext"
        case "zip", "gz", "tgz", "tar", "bz2", "xz", "7z", "rar": return "archivebox"
        case "txt", "log", "md", "csv", "json", "xml", "yml", "yaml", "conf", "cfg", "ini": return "doc.text"
        case "sh", "py", "rb", "js", "ts", "swift", "c", "h", "go", "rs", "java", "php", "pl": return "chevron.left.forwardslash.chevron.right"
        default: return isSymlink ? "link" : "doc"
        }
    }
}

extension SSHConnection {
    /// Lists a remote directory. Returns the resolved absolute path and entries
    /// (folders first), with sizes and dates when the server's `ls` provides them.
    func listDirectory(_ path: String) async throws -> (path: String, entries: [RemoteEntry]) {
        let marker = "__GREYLINK_PWD__"
        let command = "cd \(ShellQuote.path(path)) && echo \(marker)\"$(pwd)\" && LC_ALL=C ls -lAp"
        let result = try await run(command)
        if let status = result.exitStatus, status != 0 {
            let message = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SCPError.remote(message.isEmpty ? "Can't open \(path)" : message)
        }
        var resolved = path
        var entries: [RemoteEntry] = []
        for line in result.output.split(separator: "\n", omittingEmptySubsequences: true) {
            let s = String(line)
            if s.hasPrefix(marker) { resolved = String(s.dropFirst(marker.count)); continue }
            if s.hasPrefix("total ") { continue }
            if let entry = Self.parseLsLine(s) { entries.append(entry) }
        }
        entries.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return (resolved, entries)
    }

    /// Parses one line of `ls -lAp`:  perms links owner group size mon day time|year name
    static func parseLsLine(_ line: String) -> RemoteEntry? {
        // Device files show "major, minor" instead of a size, which adds one column.
        let isDevice = line.first == "b" || line.first == "c"
        let fields = line.split(separator: " ", maxSplits: isDevice ? 9 : 8, omittingEmptySubsequences: true)
        let n = isDevice ? 10 : 9
        guard fields.count == n, let type = fields[0].first, "-dlbcps".contains(type) else {
            // Unrecognised format: treat the whole line as a name.
            let name = line.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return name.hasSuffix("/") ? RemoteEntry(name: String(name.dropLast()), isDirectory: true)
                                       : RemoteEntry(name: name, isDirectory: false)
        }
        var name = String(fields[n - 1]).trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let isLink = type == "l"
        if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
        let isDir = type == "d" || name.hasSuffix("/")
        if name.hasSuffix("/") { name.removeLast() }
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let size = (isDir || isDevice) ? nil : Int64(fields[4])
        let modified = "\(fields[n - 4]) \(fields[n - 3]) \(fields[n - 2])"
        return RemoteEntry(name: name, isDirectory: isDir, isSymlink: isLink, size: size, modified: modified)
    }

    func makeDirectory(_ path: String) async throws {
        try await runChecked("mkdir -- \(ShellQuote.path(path))")
    }

    func move(_ from: String, to: String) async throws {
        try await runChecked("mv -- \(ShellQuote.path(from)) \(ShellQuote.path(to))")
    }

    func remove(_ path: String, recursive: Bool) async throws {
        try await runChecked("rm \(recursive ? "-rf" : "-f") -- \(ShellQuote.path(path))")
    }

    private func runChecked(_ command: String) async throws {
        let result = try await run(command)
        if let status = result.exitStatus, status != 0 {
            let message = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SCPError.remote(message.isEmpty ? "The command failed (exit status \(status))." : message)
        }
    }
}
