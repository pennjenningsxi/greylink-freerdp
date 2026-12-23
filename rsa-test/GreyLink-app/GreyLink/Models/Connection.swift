// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// The protocols GreyLink can speak.
enum ConnectionProtocol: String, Codable, CaseIterable, Identifiable, Hashable {
    case ssh
    case scp
    case rdp

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ssh: return "SSH"
        case .scp: return "SCP"
        case .rdp: return "RDP"
        }
    }

    var longName: String {
        switch self {
        case .ssh: return "Secure Shell"
        case .scp: return "Secure Copy"
        case .rdp: return "Remote Desktop"
        }
    }

    var defaultPort: Int {
        switch self {
        case .ssh, .scp: return 22
        case .rdp: return 3389
        }
    }

    var systemImage: String {
        switch self {
        case .ssh: return "terminal"
        case .scp: return "arrow.up.arrow.down.circle"
        case .rdp: return "display"
        }
    }
}

/// Options that only apply to RDP connections.
struct RDPOptions: Codable, Hashable {
    enum ScreenMode: Int, Codable, CaseIterable, Identifiable {
        case windowed = 1
        case fullScreen = 2
        var id: Int { rawValue }
        var displayName: String { self == .fullScreen ? "Full screen" : "Windowed" }
    }

    /// Remote desktop size for GreyLink's built-in RDP client.
    enum Resolution: String, Codable, CaseIterable, Identifiable {
        case fitScreen, hd720, hdPlus900, fullHD1080, qhd1440
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .fitScreen: return "Fit to screen"
            case .hd720: return "1280 × 720"
            case .hdPlus900: return "1600 × 900"
            case .fullHD1080: return "1920 × 1080"
            case .qhd1440: return "2560 × 1440"
            }
        }
        var fixedSize: (Int, Int)? {
            switch self {
            case .fitScreen: return nil
            case .hd720: return (1280, 720)
            case .hdPlus900: return (1600, 900)
            case .fullHD1080: return (1920, 1080)
            case .qhd1440: return (2560, 1440)
            }
        }
    }

    var domain: String = ""
    var gateway: String = ""
    var screenMode: ScreenMode = .fullScreen
    var redirectClipboard: Bool = true
    var playAudioOnDevice: Bool = true
    var resolution: Resolution = .fitScreen
    var adminSession: Bool = false

    init() {}

    enum CodingKeys: String, CodingKey {
        case domain, gateway, screenMode, redirectClipboard, playAudioOnDevice, resolution, adminSession
    }

    // Tolerant decoding: profiles saved by older builds lack the newer keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        gateway = try c.decodeIfPresent(String.self, forKey: .gateway) ?? ""
        screenMode = try c.decodeIfPresent(ScreenMode.self, forKey: .screenMode) ?? .fullScreen
        redirectClipboard = try c.decodeIfPresent(Bool.self, forKey: .redirectClipboard) ?? true
        playAudioOnDevice = try c.decodeIfPresent(Bool.self, forKey: .playAudioOnDevice) ?? true
        resolution = try c.decodeIfPresent(Resolution.self, forKey: .resolution) ?? .fitScreen
        adminSession = try c.decodeIfPresent(Bool.self, forKey: .adminSession) ?? false
    }
}

/// A saved connection profile.
struct Connection: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var kind: ConnectionProtocol
    var host: String
    var port: Int
    /// Saved login to use. `nil` means "ask every time".
    var credentialID: UUID?
    /// SSH key from the library to sign in with (SSH/SCP). Overrides the login's own method;
    /// the username still comes from the login, or is asked for.
    var sshKeyID: UUID?
    var notes: String = ""
    var isFavorite: Bool = false
    /// Default remote folder for SCP browsing and uploads.
    var scpRemoteDirectory: String = "~"
    var rdp: RDPOptions = RDPOptions()
    /// Up to three snippets of text that can be pasted into this connection's SSH sessions.
    var macros: [String] = Connection.emptyMacros
    /// SSH keepalive interval in seconds (0 = off). Also used for SCP.
    var keepAliveSeconds: Int = 30
    /// Terminal colors for SSH sessions.
    var terminalTheme: TerminalTheme = .standard
    var createdAt: Date = Date()
    var lastConnectedAt: Date?

    init(name: String = "",
         kind: ConnectionProtocol = .ssh,
         host: String = "",
         port: Int? = nil,
         credentialID: UUID? = nil) {
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port ?? kind.defaultPort
        self.credentialID = credentialID
    }

    /// "host" or "host:port" when the port is not the protocol default.
    var addressDescription: String {
        port == kind.defaultPort ? host : "\(host):\(port)"
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !host.trimmingCharacters(in: .whitespaces).isEmpty
            && (1...65535).contains(port)
    }

    // Tolerant decoding so profiles survive future app updates that add fields.
    enum CodingKeys: String, CodingKey {
        case id, name, kind, host, port, credentialID, sshKeyID, notes, isFavorite,
             scpRemoteDirectory, rdp, macros, terminalTheme, keepAliveSeconds, createdAt, lastConnectedAt
    }

    static let macroCount = 3
    static let emptyMacros = Array(repeating: "", count: macroCount)

    /// The macros that have text, numbered from 1.
    var definedMacros: [TerminalMacro] {
        macros.prefix(Self.macroCount).enumerated().compactMap { i, text in
            text.isEmpty ? nil : TerminalMacro(number: i + 1, text: text)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(ConnectionProtocol.self, forKey: .kind)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? kind.defaultPort
        credentialID = try c.decodeIfPresent(UUID.self, forKey: .credentialID)
        sshKeyID = try c.decodeIfPresent(UUID.self, forKey: .sshKeyID)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        scpRemoteDirectory = try c.decodeIfPresent(String.self, forKey: .scpRemoteDirectory) ?? "~"
        rdp = try c.decodeIfPresent(RDPOptions.self, forKey: .rdp) ?? RDPOptions()
        let saved = try c.decodeIfPresent([String].self, forKey: .macros) ?? []
        macros = Array((saved + Self.emptyMacros).prefix(Self.macroCount))
        terminalTheme = (try? c.decodeIfPresent(TerminalTheme.self, forKey: .terminalTheme)) ?? .standard
        keepAliveSeconds = (try? c.decodeIfPresent(Int.self, forKey: .keepAliveSeconds)) ?? 30
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
    }
}

/// A saved snippet of text for pasting into an SSH session: one of the connection's own
/// macros, or a named global macro (Settings › Global Macros).
struct TerminalMacro: Identifiable, Hashable {
    let number: Int
    let text: String
    /// Set for global macros; menus show only this name.
    var globalName: String? = nil

    var isGlobal: Bool { globalName != nil }
    var id: String { "\(isGlobal ? "g" : "h")\(number)" }

    /// Host macros: "Macro 1: ls -la" (first line, shortened). Global macros: just the name.
    var menuTitle: String {
        if let globalName {
            let name = globalName.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? "Global Macro \(number)" : name
        }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        let short = trimmed.count > 28 ? String(trimmed.prefix(27)) + "…" : trimmed
        return short.isEmpty ? "Macro \(number)" : "Macro \(number): \(short)"
    }

    var systemImage: String { isGlobal ? "\(number).circle" : "\(number).square" }
}
