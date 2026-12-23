// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI
import SwiftTerm

struct TerminalSessionView: View {
    @ObservedObject var model: TerminalSessionModel
    var onClose: () -> Void
    @State private var selectionSnapshot: SelectionSnapshot?
    /// Observed so the Paste menu shows macro edits straight away.
    @EnvironmentObject private var connections: ConnectionStore
    @EnvironmentObject private var globalMacros: GlobalMacroStore

    private struct SelectionSnapshot: Identifiable {
        let id = UUID()
        let text: String
        let topLine: Int
    }

    private func openSelection() {
        let snap = model.textSnapshot()
        selectionSnapshot = SelectionSnapshot(text: snap.text, topLine: snap.topLine)
    }

    var body: some View {
        ZStack {
            Color(model.palette.backgroundColor).ignoresSafeArea(edges: .bottom)
            TerminalHost(model: model)
            if !(model.status == .connected || isEnded) {
                Color.black.opacity(0.75).allowsHitTesting(false)
            }
            SSHStatusOverlay(model: model, onClose: onClose)
                .padding()
        }
        .navigationTitle(model.title.isEmpty ? model.connection.name : model.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if model.isLogging { RecordingBadge() }
                StatusPill(status: model.status)
                Button(action: openSelection) {
                    Label("Select Text", systemImage: "character.cursor.ibeam")
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .background {
                    Button("Copy") { model.copySelection() }
                        .keyboardShortcut("c", modifiers: .command)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
                Menu {
                    Section("Text") {
                        Button(action: openSelection) { Label("Select Text…", systemImage: "character.cursor.ibeam") }
                        Button { model.copySelection() } label: { Label("Copy Selection", systemImage: "doc.on.doc") }
                        Button { model.pasteClipboard() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                            .disabled(model.status != .connected)
                        ForEach(model.macros.filter { !$0.isGlobal }) { macro in
                            Button { model.paste(macro.text) } label: { Label(macro.menuTitle, systemImage: macro.systemImage) }
                                .disabled(model.status != .connected)
                        }
                    }
                    let globals = model.macros.filter(\.isGlobal)
                    if !globals.isEmpty {
                        Section("Global Macros") {
                            ForEach(globals) { macro in
                                Button { model.paste(macro.text) } label: { Label(macro.menuTitle, systemImage: macro.systemImage) }
                                    .disabled(model.status != .connected)
                            }
                        }
                    }
                    Section("Text Size") {
                        Button { model.adjustFont(by: 1) } label: { Label("Larger", systemImage: "textformat.size.larger") }
                        Button { model.adjustFont(by: -1) } label: { Label("Smaller", systemImage: "textformat.size.smaller") }
                        Button { model.refreshDisplay() } label: { Label("Refresh Display", systemImage: "arrow.triangle.2.circlepath") }
                    }
                    Section("Send") {
                        Button("Ctrl-C") { model.send([0x03]) }
                        Button("Ctrl-D") { model.send([0x04]) }
                        Button("Ctrl-Z") { model.send([0x1A]) }
                        Button("Esc") { model.send([0x1B]) }
                    }
                    if let url = model.logFileURL {
                        Section("Log") {
                            ShareLink(item: url) { Label("Share Current Log", systemImage: "doc.text") }
                        }
                    }
                    Section {
                        if model.status == .connected {
                            Button(role: .destructive) { model.disconnect() } label: {
                                Label("Disconnect", systemImage: "bolt.slash")
                            }
                        } else {
                            Button { model.reconnect() } label: {
                                Label("Reconnect", systemImage: "arrow.clockwise")
                            }
                        }
                        Button(role: .destructive, action: onClose) {
                            Label("Close Session", systemImage: "xmark.circle")
                        }
                    }
                } label: {
                    Label("Session", systemImage: "ellipsis.circle")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if case .disconnected(let reason) = model.status {
                HStack {
                    Text(reason ?? "Disconnected").font(.footnote).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Button("Close", action: onClose)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Reconnect") { model.reconnect() }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                        .controlSize(.small)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
            }
        }
        .overlay(alignment: .top) { SecurityWarningBanner(model: model) }
        .sheet(item: $selectionSnapshot) { snap in
            TerminalTextSelectionView(text: snap.text, topLine: snap.topLine, fontSize: model.fontSize,
                                      macros: model.macros) { text in
                model.paste(text)
            }
        }
        .hostKeyPrompt(for: model)
    }

    private var isEnded: Bool {
        if case .disconnected = model.status { return true }
        return false
    }
}

/// Hosts the session's long-lived SwiftTerm view inside SwiftUI.
private struct TerminalHost: UIViewRepresentable {
    @ObservedObject var model: TerminalSessionModel

    func makeUIView(context: Context) -> TerminalContainerView {
        let container = TerminalContainerView()
        container.onScaleChange = { [weak model] scale in model?.setDisplayScale(scale) }
        container.attach(model.terminalView)
        container.keyRow.send = { [weak model] bytes in model?.send(bytes) }
        container.keyRow.applicationCursor = { [weak model] in
            model?.terminalView.getTerminal().applicationCursor ?? false
        }
        container.keyRow.showKeyboard = { [weak model] withControl in
            guard let view = model?.terminalView else { return }
            if withControl { (view.inputAccessoryView as? TerminalAccessory)?.controlModifier = true }
            _ = view.becomeFirstResponder()
        }
        return container
    }

    func updateUIView(_ container: TerminalContainerView, context: Context) {
        container.backgroundColor = model.palette.backgroundColor
        container.keyRowEnabled = model.status == .connected
        if model.terminalView.superview !== container {
            container.onScaleChange = { [weak model] scale in model?.setDisplayScale(scale) }
            container.attach(model.terminalView)
        }
        if model.status == .connected, !model.terminalView.isFirstResponder {
            DispatchQueue.main.async { _ = model.terminalView.becomeFirstResponder() }
        }
    }
}

/// Keeps terminal text crisp:
/// * the terminal is laid out on whole device pixels (SwiftUI can hand us fractional
///   origins, which makes glyphs render between pixels and look soft);
/// * the backing store is redrawn, never stretched, when the size changes (folding or
///   unfolding the iPhone Duo, rotation, split-view resizing, keyboard show/hide);
/// * the render scale follows the screen the view is on and is refreshed when the app
///   comes back to the foreground (iOS can restore a scaled snapshot).
final class TerminalContainerView: UIView {
    private weak var terminal: UIView?
    private var lastSize: CGSize = .zero
    /// How much of this view the keyboard (with its Esc / Ctrl / arrow bar, or the shortcut bar
    /// shown with a hardware keyboard) covers. The terminal stops above it so the bottom lines
    /// and the prompt never sit underneath.
    private var keyboardOverlap: CGFloat = 0
    private var keyboardFrame: CGRect?
    /// Esc / Ctrl / Tab / arrows, shown at the bottom while no keyboard is on screen.
    let keyRow = TerminalKeyRow()
    /// Whether the key row may show (only while connected).
    var keyRowEnabled = false {
        didSet { if keyRowEnabled != oldValue { setNeedsLayout() } }
    }

    /// True while the iOS keyboard, or SwiftTerm's own key row on its own (hardware keyboard), is on screen.
    private var keyboardOnScreen: Bool {
        guard let kb = keyboardFrame, let screen = window?.windowScene?.screen else { return false }
        return kb.height > 1 && kb.minY < screen.bounds.height - 1
    }
    /// Tells the session the screen scale so it can pick a pixel-aligned font size.
    var onScaleChange: (@MainActor (CGFloat) -> Void)?

    private var currentScale: CGFloat {
        max(window?.windowScene?.screen.scale ?? traitCollection.displayScale, 1)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        keyRow.isHidden = true
        addSubview(keyRow)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: TerminalContainerView, _: UITraitCollection) in
            view.refresh()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardHidden(_:)),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        keyboardFrame = frame
        updateKeyboardOverlap()
    }

    @objc private func keyboardHidden(_ note: Notification) {
        keyboardFrame = nil
        updateKeyboardOverlap()
    }

    /// The keyboard frame is in screen coordinates; measure how far it reaches into this view.
    private func updateKeyboardOverlap() {
        var overlap: CGFloat = 0
        if let kb = keyboardFrame, let screen = window?.windowScene?.screen {
            let local = screen.coordinateSpace.convert(kb, to: self)
            // Only a keyboard docked across this view counts (not a floating iPad keyboard).
            if local.minX <= bounds.minX + 1, local.maxX >= bounds.maxX - 1, local.minY < bounds.maxY {
                overlap = max(0, bounds.maxY - max(local.minY, bounds.minY))
            }
        }
        if overlap != keyboardOverlap {
            keyboardOverlap = overlap
            setNeedsLayout()
        }
        // The key row appears or hides as the keyboard does.
        if keyRow.isHidden == (keyRowEnabled && !keyboardOnScreen) { setNeedsLayout() }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(_ view: UIView) {
        view.removeFromSuperview()
        view.autoresizingMask = []
        view.contentMode = .redraw
        view.layer.shouldRasterize = false
        terminal = view
        addSubview(view)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let terminal else { return }
        let scale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        let s = max(scale, 1)
        // Snap the terminal's frame to the device pixel grid, in window coordinates.
        let originInWindow = convert(CGPoint.zero, to: nil)
        let dx = (originInWindow.x * s).rounded() / s - originInWindow.x
        let dy = (originInWindow.y * s).rounded() / s - originInWindow.y
        let width = ((bounds.width - dx) * s).rounded(.down) / s
        // Keep the bottom rows clear of the keyboard and anything else covering the bottom edge.
        updateKeyboardOverlap()
        var covered = max(keyboardOverlap, safeAreaInsets.bottom)
        let showRow = keyRowEnabled && !keyboardOnScreen
        keyRow.isHidden = !showRow
        if showRow {
            let rowHeight = TerminalKeyRow.height
            keyRow.frame = CGRect(x: 0, y: bounds.height - covered - rowHeight, width: bounds.width, height: rowHeight)
            bringSubviewToFront(keyRow)
            covered += rowHeight
        }
        let height = ((bounds.height - dy - covered) * s).rounded(.down) / s
        let frame = CGRect(x: dx, y: dy, width: max(width, 0), height: max(height, 0))
        if terminal.frame != frame { terminal.frame = frame }
        if frame.size != lastSize {
            lastSize = frame.size
            redrawAll(terminal)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    @objc private func refresh() {
        guard let terminal else { return }
        let scale = currentScale
        onScaleChange?(scale)
        applyScale(scale, to: terminal)
        setNeedsLayout()
        redrawAll(terminal)
    }

    private func applyScale(_ scale: CGFloat, to view: UIView) {
        if view.contentScaleFactor != scale { view.contentScaleFactor = scale }
        view.layer.contentsScale = scale
        view.subviews.forEach { applyScale(scale, to: $0) }
    }

    private func redrawAll(_ view: UIView) {
        view.setNeedsDisplay()
        view.subviews.forEach { redrawAll($0) }
    }
}
