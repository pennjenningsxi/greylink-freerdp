// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// Writes a transcript of one session to `Documents/Logs/CONNECTION-YYYY-MM-DD-HHMM.log`.
///
/// * Output from the remote host is written as it arrives (optionally with ANSI
///   escape codes removed and each line prefixed with a time stamp).
/// * Input typed by the user is recorded as separate, clearly marked lines:
///   `[11:02:13] >>> ls -la`
/// * Protocol events (connect, transfers, disconnect, errors) are written as
///   `[11:02:13] *** message` lines.
///
/// If two sessions to the same connection start in the same minute they share the
/// file name; the second session is appended below a separator rather than
/// overwriting the first.
final class SessionLogger: @unchecked Sendable {
    let fileURL: URL
    let connectionName: String

    private let queue = DispatchQueue(label: "com.greyxi.GreyLink.session-logger")
    private var handle: FileHandle?
    private let stripANSI: Bool
    private let logKeystrokes: Bool
    private let timestamps: Bool
    /// When true (SCP sessions), only transfer records written with `logTransfer`
    /// reach the file; input, output and other events are skipped.
    var transfersOnly = false
    private var stripper = ANSIStripper()
    private var atLineStart = true
    private var pendingInput: [UInt8] = []

    // MARK: - Locations

    static var logsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// `CONNECTION-YYYY-MM-DD-HHMM.log`
    static func fileName(connectionName: String, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "\(sanitize(connectionName))-\(formatter.string(from: date)).log"
    }

    /// Keeps the connection name readable but removes characters that are not
    /// allowed (or are awkward) in file names.
    static func sanitize(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = name.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? "CONNECTION" : trimmed
    }

    // MARK: - Lifecycle

    /// Returns a logger when "Log all sessions" is switched on in Settings, otherwise nil.
    static func startIfEnabled(for connection: Connection, username: String?) -> SessionLogger? {
        guard AppSettings.loggingEnabled else { return nil }
        return try? SessionLogger(connection: connection, username: username)
    }

    init(connection: Connection,
         username: String?,
         date: Date = Date(),
         stripANSI: Bool = AppSettings.logStripANSI,
         logKeystrokes: Bool = AppSettings.logKeystrokes,
         timestamps: Bool = AppSettings.logTimestamps) throws {
        self.connectionName = connection.name
        self.stripANSI = stripANSI
        self.logKeystrokes = logKeystrokes
        self.timestamps = timestamps
        self.fileURL = Self.logsDirectory.appendingPathComponent(Self.fileName(connectionName: connection.name, date: date))

        let fm = FileManager.default
        let appending = fm.fileExists(atPath: fileURL.path)
        if !appending {
            fm.createFile(atPath: fileURL.path, contents: nil,
                          attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        handle = try FileHandle(forWritingTo: fileURL)
        try handle?.seekToEnd()

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = .current
        var header = appending ? "\n\n" : ""
        header += """
        ================================================================
         GreyLink session log — \(AppInfo.motto)
         Connection : \(connection.name)
         Protocol   : \(connection.kind.displayName)
         Host       : \(connection.host):\(connection.port)
         User       : \(username ?? "-")
         Started    : \(iso.string(from: date))
         App        : GreyLink \(AppInfo.version)
        ================================================================

        """
        writeRaw(Array(header.utf8))
    }

    deinit {
        try? handle?.close()
    }

    // MARK: - Writing

    /// Bytes received from the remote host.
    func logOutput(_ bytes: [UInt8]) {
        if transfersOnly { return }
        queue.async { [self] in
            let clean = stripANSI ? stripper.process(bytes) : bytes
            guard !clean.isEmpty else { return }
            if timestamps && stripANSI {
                var out: [UInt8] = []
                out.reserveCapacity(clean.count + 16)
                for byte in clean {
                    if atLineStart {
                        out.append(contentsOf: Array("[\(Self.clock())] ".utf8))
                        atLineStart = false
                    }
                    out.append(byte)
                    if byte == 0x0A { atLineStart = true }
                }
                writeRaw(out)
            } else {
                writeRaw(clean)
            }
        }
    }

    /// Bytes the user typed / sent to the remote host.
    func logInput(_ bytes: [UInt8]) {
        guard logKeystrokes, !transfersOnly else { return }
        queue.async { [self] in
            // Escape sequences from special keys usually arrive as one chunk.
            if bytes.first == 0x1B, bytes.count > 1 {
                flushInput(suffix: Self.describeEscape(bytes))
                return
            }
            for byte in bytes {
                switch byte {
                case 0x0D, 0x0A:
                    flushInput(suffix: nil, force: true)
                case 0x7F, 0x08:
                    if !pendingInput.isEmpty {
                        // Remove a whole UTF-8 scalar.
                        repeat { let b = pendingInput.removeLast(); if b & 0xC0 != 0x80 { break } } while !pendingInput.isEmpty
                    }
                case 0x09:
                    pendingInput.append(contentsOf: Array("<Tab>".utf8))
                case 0x1B:
                    pendingInput.append(contentsOf: Array("<Esc>".utf8))
                case 0x00...0x1F:
                    // Control-key combinations: 0x03 -> <Ctrl-C>
                    let letter = Character(UnicodeScalar(byte + 0x40))
                    flushInput(suffix: "<Ctrl-\(letter)>")
                default:
                    pendingInput.append(byte)
                }
            }
        }
    }

    /// A named input such as a key or mouse click, recorded inline as `<Click 10,20>`.
    /// Used by RDP sessions, where input isn't a byte stream.
    func logInputToken(_ token: String) {
        guard logKeystrokes, !transfersOnly else { return }
        queue.async { [self] in
            if token == "Enter" {
                flushInput(suffix: nil, force: true)
            } else {
                pendingInput.append(contentsOf: Array("<\(token)>".utf8))
            }
        }
    }

    /// A protocol-level event, e.g. "Connected", "Uploaded report.pdf (24 KB)".
    func logEvent(_ message: String) {
        if transfersOnly { return }
        queue.async { [self] in
            let prefix = atLineStart ? "" : "\n"
            atLineStart = true
            writeRaw(Array("\(prefix)[\(Self.clock())] *** \(message)\n".utf8))
        }
    }

    /// A completed (or failed) file transfer: a time-stamped summary line followed by
    /// indented detail lines (one per file).
    func logTransfer(_ summary: String, details: [String]) {
        queue.async { [self] in
            let prefix = atLineStart ? "" : "\n"
            atLineStart = true
            var text = "\(prefix)[\(Self.clock())] \(summary)\n"
            for line in details { text += "           \(line)\n" }
            writeRaw(Array(text.utf8))
        }
    }

    func close(reason: String = "Session ended") {
        logEvent(reason)
        queue.async { [self] in
            if !pendingInput.isEmpty { flushInput(suffix: nil) }
            try? handle?.synchronize()
            try? handle?.close()
            handle = nil
        }
    }

    // MARK: - Helpers (run on `queue`)

    private func flushInput(suffix: String?, force: Bool = false) {
        guard force || !pendingInput.isEmpty || suffix != nil else { return }
        var text = String(decoding: pendingInput, as: UTF8.self)
        if let suffix { text += suffix }
        pendingInput.removeAll(keepingCapacity: true)
        let prefix = atLineStart ? "" : "\n"
        atLineStart = true
        writeRaw(Array("\(prefix)[\(Self.clock())] >>> \(text)\n".utf8))
    }

    private func writeRaw(_ bytes: [UInt8]) {
        guard let handle, !bytes.isEmpty else { return }
        handle.write(Data(bytes))
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static func clock() -> String { clockFormatter.string(from: Date()) }

    private static func describeEscape(_ bytes: [UInt8]) -> String {
        let s = String(decoding: bytes.dropFirst(), as: UTF8.self)
        switch s {
        case "[A", "OA": return "<Up>"
        case "[B", "OB": return "<Down>"
        case "[C", "OC": return "<Right>"
        case "[D", "OD": return "<Left>"
        case "[H", "OH", "[1~": return "<Home>"
        case "[F", "OF", "[4~": return "<End>"
        case "[5~": return "<PgUp>"
        case "[6~": return "<PgDn>"
        case "[3~": return "<Del>"
        case "[2~": return "<Ins>"
        case "OP": return "<F1>"
        case "OQ": return "<F2>"
        case "OR": return "<F3>"
        case "OS": return "<F4>"
        default:
            if bytes.count == 2 { return "<Alt-\(s)>" }
            return "<Esc\(s)>"
        }
    }
}

/// Streaming removal of ANSI/VT100 escape sequences so logs read as plain text.
/// Keeps state between chunks because sequences can be split across packets.
struct ANSIStripper {
    private enum State { case normal, escape, csi, osc, oscEscape, charset }
    private var state: State = .normal
    private var lastWasCR = false

    mutating func process(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        for byte in input {
            switch state {
            case .normal:
                switch byte {
                case 0x1B: state = .escape
                case 0x0D: lastWasCR = true; continue
                case 0x0A: out.append(0x0A)
                case 0x09: out.append(0x09)
                case 0x00...0x1F, 0x7F: break     // bell, backspace, etc.
                default:
                    if lastWasCR, !out.isEmpty, out.last != 0x0A {
                        // A bare carriage return redraws the line; start a new one instead.
                        out.append(0x0A)
                    }
                    out.append(byte)
                }
                lastWasCR = false
            case .escape:
                switch byte {
                case UInt8(ascii: "["): state = .csi
                case UInt8(ascii: "]"): state = .osc
                case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"): state = .charset
                default: state = .normal           // two-byte sequence, e.g. ESC =
                }
            case .csi:
                if (0x40...0x7E).contains(byte) { state = .normal }
            case .osc:
                if byte == 0x07 { state = .normal } else if byte == 0x1B { state = .oscEscape }
            case .oscEscape:
                state = .normal                     // ESC \ terminates OSC
            case .charset:
                state = .normal
            }
        }
        return out
    }
}
