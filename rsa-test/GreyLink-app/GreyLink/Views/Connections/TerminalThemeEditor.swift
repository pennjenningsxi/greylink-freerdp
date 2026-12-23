// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// Edit Connection › Colors: pick a theme or custom colors, with a live sample terminal
/// to test them (including colored program output) before saving.
struct TerminalThemeSection: View {
    @Binding var theme: TerminalTheme

    var body: some View {
        Section {
            Picker("Theme", selection: presetBinding) {
                ForEach(TerminalTheme.Preset.allCases) { Text($0.displayName).tag($0) }
            }
            if theme.preset == .custom {
                ColorPicker("Background", selection: colorBinding(\.background), supportsOpacity: false)
                ColorPicker("Text", selection: colorBinding(\.foreground), supportsOpacity: false)
                ColorPicker("Cursor", selection: colorBinding(\.cursor), supportsOpacity: false)
            }
            TerminalThemePreview(palette: theme.palette)
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            if let warning = contrastWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Colors")
        } footer: {
            Text("The preview shows a prompt, colored file names and an error, the way most servers color their output. Saving applies the colors to open sessions straight away. Tip: give production servers the red theme so you always know where you're typing.")
        }
    }

    /// Switching to Custom starts from the theme you were on, so you can adjust it.
    private var presetBinding: Binding<TerminalTheme.Preset> {
        Binding(get: { theme.preset }, set: { newValue in
            if newValue == .custom, theme.preset != .custom {
                let p = theme.palette
                theme.background = p.background
                theme.foreground = p.foreground
                theme.cursor = p.cursor
            }
            theme.preset = newValue
        })
    }

    private func colorBinding(_ key: WritableKeyPath<TerminalTheme, String>) -> Binding<Color> {
        Binding(get: { Color(UIColor(hex: theme[keyPath: key]) ?? .gray) },
                set: { theme[keyPath: key] = UIColor($0).hexString })
    }

    /// Warns when text would be hard to read on the background.
    private var contrastWarning: String? {
        let p = theme.palette
        let ratio = Self.contrast(p.foregroundColor, p.backgroundColor)
        return ratio < 3 ? String(format: "Text and background are too similar (contrast %.1f:1). Aim for at least 4.5:1.", ratio) : nil
    }

    static func contrast(_ a: UIColor, _ b: UIColor) -> Double {
        func luminance(_ c: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, al: CGFloat = 0
            c.getRed(&r, green: &g, blue: &bl, alpha: &al)
            func lin(_ x: CGFloat) -> Double { let v = Double(x); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(bl)
        }
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

/// A small fake terminal drawn with the palette.
struct TerminalThemePreview: View {
    let palette: TerminalPalette

    private var fg: Color { Color(palette.foregroundColor) }
    private func ansi(_ i: Int) -> Color { Color(palette.ansiColors[i]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            prompt(command: "ls")
            (Text("Documents  ").foregroundColor(ansi(12)).bold()
             + Text("notes.txt  ").foregroundColor(fg)
             + Text("deploy.sh  ").foregroundColor(ansi(10)).bold()
             + Text("backup.tar.gz").foregroundColor(ansi(9)).bold())
            prompt(command: "cat missing.txt")
            Text("cat: missing.txt: No such file or directory").foregroundColor(ansi(1))
            prompt(command: "git status")
            (Text("modified:   ").foregroundColor(fg) + Text("app/config.yml").foregroundColor(ansi(3)))
            HStack(spacing: 0) {
                promptText
                Rectangle().fill(Color(palette.cursorColor)).frame(width: 8, height: 15)
            }
            swatches.padding(.top, 6)
        }
        .font(.system(size: 13, design: .monospaced))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(palette.backgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.gray.opacity(0.35)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Terminal color preview")
    }

    private var promptText: Text {
        Text("user@server").foregroundColor(ansi(10)).bold()
            + Text(":").foregroundColor(fg)
            + Text("~").foregroundColor(ansi(12)).bold()
            + Text("$ ").foregroundColor(fg)
    }

    private func prompt(command: String) -> some View {
        promptText + Text(command).foregroundColor(fg)
    }

    /// The 16 terminal colors: normal on top, bright below.
    private var swatches: some View {
        VStack(spacing: 2) {
            ForEach(0..<2) { row in
                HStack(spacing: 2) {
                    ForEach(0..<8) { col in
                        Rectangle().fill(ansi(row * 8 + col)).frame(height: 10)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
