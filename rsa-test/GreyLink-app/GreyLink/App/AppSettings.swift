// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation

/// UserDefaults keys. Views bind with `@AppStorage(SettingsKey.x)`;
/// non-UI code reads through `AppSettings`.
enum SettingsKey {
    static let loggingEnabled = "logging.enabled"
    static let logStripANSI = "logging.stripANSI"
    static let logKeystrokes = "logging.keystrokes"
    static let logTimestamps = "logging.timestamps"
    static let terminalFontSize = "terminal.fontSize"
    static let terminalType = "terminal.type"
    static let requireUnlock = "security.requireUnlock"
    static let cloudSync = "sync.iCloudKeychain"
}

enum AppSettings {
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            SettingsKey.loggingEnabled: false,
            SettingsKey.logStripANSI: true,
            SettingsKey.logKeystrokes: true,
            SettingsKey.logTimestamps: true,
            SettingsKey.terminalFontSize: 13.0,
            SettingsKey.terminalType: "xterm-256color",
            SettingsKey.requireUnlock: false,
            SettingsKey.cloudSync: false
        ])
    }

    static var loggingEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.loggingEnabled) }
    static var logStripANSI: Bool { UserDefaults.standard.bool(forKey: SettingsKey.logStripANSI) }
    static var logKeystrokes: Bool { UserDefaults.standard.bool(forKey: SettingsKey.logKeystrokes) }
    static var logTimestamps: Bool { UserDefaults.standard.bool(forKey: SettingsKey.logTimestamps) }
    static var terminalFontSize: Double { UserDefaults.standard.double(forKey: SettingsKey.terminalFontSize) }
    static var terminalType: String { UserDefaults.standard.string(forKey: SettingsKey.terminalType) ?? "xterm-256color" }
}

enum AppInfo {
    /// "© 2026 GreyXI LLC. All rights reserved." (shows a year range from 2027 on).
    static var copyright: String {
        let year = Calendar.current.component(.year, from: Date())
        let years = year > 2026 ? "2026–\(year)" : "2026"
        return "© \(years) GreyXI LLC. All rights reserved."
    }

    static let name = "GreyLink"
    static let motto = "One App. Every connection."

    /// Marketing version, e.g. "1.0" (MARKETING_VERSION).
    static var marketingVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    /// Build number, e.g. "3" (CURRENT_PROJECT_VERSION). Bump it for every build.
    static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "29"
    }

    /// "V (B)", e.g. "1.0 (3)".
    static var version: String { "\(marketingVersion) (\(buildNumber))" }
}
