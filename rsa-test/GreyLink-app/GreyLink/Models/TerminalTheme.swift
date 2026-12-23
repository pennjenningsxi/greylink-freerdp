// Copyright © 2026 GreyXI LLC. All rights reserved.

import UIKit

/// A connection's terminal colors: a ready-made theme, or custom background / text / cursor.
struct TerminalTheme: Codable, Hashable {
    enum Preset: String, Codable, CaseIterable, Identifiable {
        case greyLink, green, amber, turboPascal, turboDark, solarizedDark, solarizedLight, light, production, testing, custom
        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .greyLink: return "GreyLink (white on black)"
            case .green: return "Green Screen"
            case .amber: return "Amber"
            case .turboPascal: return "Turbo"
            case .turboDark: return "Turbo Dark"
            case .solarizedDark: return "Solarized Dark"
            case .solarizedLight: return "Solarized Light"
            case .light: return "Light"
            case .production: return "Production (red)"
            case .testing: return "Testing (blue)"
            case .custom: return "Custom"
            }
        }
    }

    var preset: Preset = .greyLink
    /// Used when `preset` is `.custom`. "#RRGGBB".
    var background = "#000000"
    var foreground = "#E6E6E6"
    var cursor = "#8C8C8C"

    static let standard = TerminalTheme()

    enum CodingKeys: String, CodingKey { case preset, background, foreground, cursor }

    init(preset: Preset = .greyLink, background: String = "#000000", foreground: String = "#E6E6E6", cursor: String = "#8C8C8C") {
        self.preset = preset
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = (try? c.decode(Preset.self, forKey: .preset)) ?? .greyLink
        background = (try? c.decode(String.self, forKey: .background)) ?? "#000000"
        foreground = (try? c.decode(String.self, forKey: .foreground)) ?? "#E6E6E6"
        cursor = (try? c.decode(String.self, forKey: .cursor)) ?? "#8C8C8C"
    }

    /// The colors to draw with.
    var palette: TerminalPalette {
        switch preset {
        case .greyLink:
            return TerminalPalette(background: "#000000", foreground: "#E6E6E6", cursor: "#8C8C8C", ansi: TerminalPalette.darkANSI)
        case .green:
            return TerminalPalette(background: "#000000", foreground: "#33FF66", cursor: "#33FF66", ansi: TerminalPalette.darkANSI)
        case .amber:
            return TerminalPalette(background: "#0F0A00", foreground: "#FFB000", cursor: "#FFB000", ansi: TerminalPalette.darkANSI)
        case .turboPascal:
            // Yellow on deep navy, after the 1980s Turbo Pascal editor.
            return TerminalPalette(background: "#000080", foreground: "#FFFF55", cursor: "#FFFF55", ansi: TerminalPalette.turboPascalANSI)
        case .turboDark:
            // Turbo's yellow and colors on dark grey.
            return TerminalPalette(background: "#262626", foreground: "#FFFF55", cursor: "#FFFF55", ansi: TerminalPalette.turboPascalANSI)
        case .solarizedDark:
            return TerminalPalette(background: "#002B36", foreground: "#93A1A1", cursor: "#93A1A1", ansi: TerminalPalette.solarizedANSI)
        case .solarizedLight:
            return TerminalPalette(background: "#FDF6E3", foreground: "#586E75", cursor: "#586E75", ansi: TerminalPalette.solarizedANSI)
        case .light:
            return TerminalPalette(background: "#FFFFFF", foreground: "#1E1E1E", cursor: "#555555", ansi: TerminalPalette.lightANSI)
        case .production:
            return TerminalPalette(background: "#2A0707", foreground: "#F5E6E6", cursor: "#FF6B6B", ansi: TerminalPalette.darkANSI)
        case .testing:
            return TerminalPalette(background: "#06152B", foreground: "#E3ECF8", cursor: "#6BA6FF", ansi: TerminalPalette.darkANSI)
        case .custom:
            let bg = UIColor(hex: background) ?? .black
            return TerminalPalette(background: background, foreground: foreground, cursor: cursor,
                                   ansi: bg.isLight ? TerminalPalette.lightANSI : TerminalPalette.darkANSI)
        }
    }
}

/// Resolved colors: background, text, cursor and the 16 standard terminal colors
/// (8 normal + 8 bright) that programs use for colored output.
struct TerminalPalette: Hashable {
    var background: String
    var foreground: String
    var cursor: String
    var ansi: [String]

    var backgroundColor: UIColor { UIColor(hex: background) ?? .black }
    var foregroundColor: UIColor { UIColor(hex: foreground) ?? .white }
    var cursorColor: UIColor { UIColor(hex: cursor) ?? .gray }
    var ansiColors: [UIColor] { ansi.map { UIColor(hex: $0) ?? .gray } }
    var isLight: Bool { backgroundColor.isLight }

    /// Black, red, green, yellow, blue, magenta, cyan, white, then the bright versions.
    static let darkANSI = ["#000000", "#E5484D", "#0DBC79", "#E5E510", "#2472C8", "#BC3FBC", "#11A8CD", "#E5E5E5",
                           "#666666", "#F14C4C", "#23D18B", "#F5F543", "#3B8EEA", "#D670D6", "#29B8DB", "#FFFFFF"]
    /// Darker colors that stay readable on a light background.
    static let lightANSI = ["#000000", "#C91B00", "#0B7A0B", "#7A6200", "#0225C7", "#B000B0", "#00868B", "#BFBFBF",
                            "#686868", "#E0321B", "#118C11", "#8A6D00", "#2E4FCF", "#CC33CC", "#0FA4A8", "#FFFFFF"]
    /// The IBM CGA palette, adjusted so colored output stays readable on the navy background:
    /// dim red, brown, magenta and dark grey use CGA's bright versions, and blue becomes light blue.
    static let turboPascalANSI = ["#000000", "#FF5555", "#00AA00", "#FFAA55", "#8888FF", "#FF55FF", "#00AAAA", "#AAAAAA",
                                  "#AAAAAA", "#FF5555", "#55FF55", "#FFFF55", "#AAAAFF", "#FF55FF", "#55FFFF", "#FFFFFF"]
    static let solarizedANSI = ["#073642", "#DC322F", "#859900", "#B58900", "#268BD2", "#D33682", "#2AA198", "#EEE8D5",
                                "#002B36", "#CB4B16", "#586E75", "#657B83", "#839496", "#6C71C4", "#93A1A1", "#FDF6E3"]
}

extension UIColor {
    /// "#RRGGBB" or "RRGGBB".
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let srgb = cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)
        if let c = srgb?.components, c.count >= 3 { r = c[0]; g = c[1]; b = c[2] } else { getRed(&r, green: &g, blue: &b, alpha: &a) }
        func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    /// Perceived brightness above the midpoint.
    var isLight: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.5
    }
}
