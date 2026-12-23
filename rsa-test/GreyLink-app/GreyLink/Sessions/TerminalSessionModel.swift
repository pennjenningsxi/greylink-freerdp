// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import UIKit
import Combine
import SwiftTerm

/// An interactive SSH shell rendered by SwiftTerm.
@MainActor
final class TerminalSessionModel: SSHSessionModel {
    /// Kept alive with the session so scrollback survives switching between sessions.
    let terminalView: TerminalView
    @Published var title: String = ""
    @Published var fontSize: Double = AppSettings.terminalFontSize
    /// The connection's color scheme, kept in step with edits to the connection.
    @Published private(set) var palette: TerminalPalette = TerminalTheme.standard.palette
    private var themeWatch: AnyCancellable?

    private var shell: SSHShellChannel?
    private var cols = 80
    private var rows = 24
    private lazy var delegateProxy = TerminalDelegateProxy(owner: self)
    /// Press-and-drag (finger, pencil) and click-and-drag (mouse) selection in the terminal.
    private(set) var dragSelection: TerminalDragSelection?

    override init(connection: Connection, credentials: CredentialStore, knownHosts: KnownHostsStore, connections: ConnectionStore) {
        terminalView = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        terminalView.contentMode = .redraw   // redraw on resize instead of stretching (blur)
        // Always clear before drawing so no remnants of previous glyphs survive (ghosting).
        terminalView.clearsContextBeforeDrawing = true
        terminalView.isOpaque = false
        terminalView.backgroundColor = .black
        super.init(connection: connection, credentials: credentials, knownHosts: knownHosts, connections: connections)
        applyTheme(connection.terminalTheme)
        // Saving new colors in Edit Connection recolors open sessions straight away.
        themeWatch = connections.$connections
            .compactMap { [id = connection.id] list in list.first { $0.id == id }?.terminalTheme }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] theme in self?.applyTheme(theme) }
        terminalView.terminalDelegate = delegateProxy
        // The container sizes the terminal to the visible area itself; no automatic scroll insets.
        terminalView.contentInsetAdjustmentBehavior = .never
        // A mouse click-and-drag selects text instead of scrolling; fingers still scroll.
        terminalView.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                                               NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        dragSelection = TerminalDragSelection(
            terminalView: terminalView,
            onPaste: { [weak self] text in self?.paste(text) },
            macros: { [weak self] in self?.macros ?? [] })
        applyFont()
    }

    /// ⌘C: copies the drag selection, or SwiftTerm's own (double-tap) selection if that's active.
    func copySelection() {
        if let drag = dragSelection, drag.hasSelection {
            drag.copyToClipboard()
        } else if terminalView.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil) {
            terminalView.copy(nil)
        }
    }

    override func didAuthenticate(_ client: SSHConnection) async throws {
        let logger = self.logger
        shell = try await client.openShell(
            term: AppSettings.terminalType,
            cols: cols, rows: rows,
            onData: { [weak self] bytes in
                logger?.logOutput(bytes)
                DispatchQueue.main.async {
                    self?.terminalView.feed(byteArray: bytes[...])
                    self?.scheduleFullRedraw()
                }
            },
            onClose: { [weak self] status in
                DispatchQueue.main.async {
                    self?.shell = nil
                    self?.remoteClosed(exitStatus: status)
                    self?.terminalView.feed(text: "\r\n\u{1b}[90m[GreyLink] Session closed.\u{1b}[0m\r\n")
                }
            })
        logger?.logEvent("Interactive shell opened (\(cols)x\(rows), \(AppSettings.terminalType))")
    }

    override func disconnect() {
        shell?.close()
        shell = nil
        super.disconnect()
        terminalView.feed(text: "\r\n\u{1b}[90m[GreyLink] Disconnected.\u{1b}[0m\r\n")
    }

    func reconnect() {
        shell = nil
        terminalView.feed(text: "\r\n\u{1b}[90m[GreyLink] Reconnecting…\u{1b}[0m\r\n")
        status = .idle
        start()
    }

    private var redrawPending = false

    /// After new output, invalidate the whole visible terminal (once per run-loop pass).
    /// SwiftTerm only redraws the rows it thinks changed; when a newline scrolls the screen
    /// the edges of the previous glyphs could survive outside those rows and new text was
    /// drawn over them, which looked like smeared / blurred lines. A full clear-and-redraw
    /// of the visible area removes every remnant.
    private func scheduleFullRedraw() {
        guard !redrawPending else { return }
        redrawPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.redrawPending = false
            self.terminalView.setNeedsDisplay(self.terminalView.bounds)
        }
    }

    /// Re-picks the font for the current screen and redraws everything.
    /// Background, text, cursor and the 16 terminal colors.
    func applyTheme(_ theme: TerminalTheme) {
        let p = theme.palette
        palette = p
        terminalView.nativeBackgroundColor = p.backgroundColor
        terminalView.nativeForegroundColor = p.foregroundColor
        terminalView.caretColor = p.cursorColor
        terminalView.backgroundColor = p.backgroundColor
        terminalView.installColors(p.ansiColors.map { c in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return SwiftTerm.Color(red: UInt16(r * 65535), green: UInt16(g * 65535), blue: UInt16(b * 65535))
        })
        terminalView.keyboardAppearance = p.isLight ? .light : .dark
        refreshDisplay()
    }

    func refreshDisplay() {
        applyFont()
        func redraw(_ v: UIView) { v.setNeedsDisplay(); v.subviews.forEach(redraw) }
        redraw(terminalView)
    }

    func adjustFont(by delta: Double) {
        fontSize = min(28, max(8, fontSize + delta))
        applyFont()
    }

    /// Screen scale the terminal is shown at (updated by the hosting view).
    private var displayScale: CGFloat = 3

    func setDisplayScale(_ scale: CGFloat) {
        guard scale > 0, abs(scale - displayScale) > 0.01 else { return }
        displayScale = scale
        applyFont()
    }

    private func applyFont() {
        // A size whose cell height and width fall on whole device pixels, so every
        // row is drawn on the pixel grid at any scroll position.
        terminalView.font = CrispFont.monospaced(near: CGFloat(fontSize), scale: displayScale)
        terminalView.setNeedsLayout()
        terminalView.setNeedsDisplay()
    }

    /// Sends text as if typed (used by the shortcut bar).
    // MARK: - Text for selection and paste

    /// The terminal's text (scrollback and screen) as plain text, plus the index of the line
    /// currently at the top of the terminal view. SwiftTerm's `getText` rejoins lines that only
    /// wrapped because they reached the edge, so a long command copies as one line.
    func textSnapshot() -> (text: String, topLine: Int) {
        let terminal = terminalView.getTerminal()
        // Number of rows in the buffer (scrollback + screen).
        let rowCount = String(decoding: terminal.getBufferAsData(), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).count - 1
        guard rowCount > 0 else { return ("", 0) }
        let end = Position(col: terminal.cols, row: rowCount - 1)
        var text = terminal.getText(start: Position(col: 0, row: 0), end: end)
        while text.hasSuffix("\n") || text.hasSuffix(" ") { text.removeLast() }

        let top = min(terminal.buffer.yDisp, rowCount - 1)
        let before = top > 0 ? terminal.getText(start: Position(col: 0, row: 0), end: Position(col: 0, row: top)) : ""
        let topLine = before.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        let lineCount = text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return (text, max(0, min(topLine, lineCount - 1)))
    }

    /// Types text into the session, as if pasted.
    func paste(_ text: String) {
        guard !text.isEmpty else { return }
        terminalView.send(txt: text)
    }

    /// Macros for the paste menus, read fresh so edits apply to open sessions.
    /// The connection's own macros first, then the global macros.
    var macros: [TerminalMacro] {
        (connections.connection(id: connection.id) ?? connection).definedMacros
            + GlobalMacroStore.shared.definedMacros
    }

    /// Pastes the clipboard into the session.
    func pasteClipboard() {
        if let text = UIPasteboard.general.string { paste(text) }
    }

    func send(_ bytes: [UInt8]) {
        userTyped(bytes)
    }

    // MARK: - Terminal callbacks

    fileprivate func userTyped(_ bytes: [UInt8]) {
        guard let shell else { return }
        logger?.logInput(bytes)
        shell.write(bytes)
    }

    fileprivate func terminalResized(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        self.cols = cols
        self.rows = rows
        shell?.resize(cols: cols, rows: rows)
    }
}

/// Bridges SwiftTerm's delegate (an NSObject-style protocol) to the session model.
final class TerminalDelegateProxy: NSObject, TerminalViewDelegate {
    weak var owner: TerminalSessionModel?

    init(owner: TerminalSessionModel) { self.owner = owner }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { owner?.userTyped(bytes) }
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { owner?.terminalResized(cols: newCols, rows: newRows) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        MainActor.assumeIsolated { owner?.title = title }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        MainActor.assumeIsolated { UIApplication.shared.open(url) }
    }

    func bell(source: TerminalView) {
        MainActor.assumeIsolated { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) {
            MainActor.assumeIsolated { UIPasteboard.general.string = text }
        }
    }

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}

/// Picks a monospaced font size close to the requested one whose line metrics
/// land on whole device pixels.
///
/// SF Mono's natural line height is fractional at most sizes (13 pt ≈ 15.5 pt per row).
/// At 3× that is 46.5 px, so every other row starts half a pixel off the grid and the
/// terminal looks sharp or soft depending on how far it has scrolled.
enum CrispFont {
    static func monospaced(near size: CGFloat, scale: CGFloat) -> UIFont {
        let s = max(scale, 1)
        var best = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        var bestScore = CGFloat.greatestFiniteMagnitude
        // Search ±0.4 pt in 0.01 pt steps.
        for step in -40...40 {
            let candidate = size + CGFloat(step) / 100
            guard candidate >= 6 else { continue }
            let font = UIFont.monospacedSystemFont(ofSize: candidate, weight: .regular)
            let lineHeight = font.ascender - font.descender + font.leading
            let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
            let score = pixelError(lineHeight, s) * 4      // rows matter most
                + pixelError(font.ascender, s) * 2         // baseline
                + pixelError(advance, s)                   // columns
                + abs(CGFloat(step)) / 400                 // stay close to the requested size
            if score < bestScore {
                bestScore = score
                best = font
            }
        }
        return best
    }

    /// Distance (in device pixels) from the nearest whole pixel.
    private static func pixelError(_ points: CGFloat, _ scale: CGFloat) -> CGFloat {
        let px = points * scale
        return abs(px - px.rounded())
    }
}
