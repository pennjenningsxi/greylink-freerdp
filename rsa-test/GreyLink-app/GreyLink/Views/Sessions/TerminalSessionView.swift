import SwiftUI
import SwiftTerm

struct TerminalSessionView: View {
    @ObservedObject var model: TerminalSessionModel
    var onClose: () -> Void
    @State private var selectionSnapshot: SelectionSnapshot?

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
            Color.black.ignoresSafeArea(edges: .bottom)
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
            TerminalTextSelectionView(text: snap.text, topLine: snap.topLine, fontSize: model.fontSize) { text in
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
        return container
    }

    func updateUIView(_ container: TerminalContainerView, context: Context) {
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
    /// Tells the session the screen scale so it can pick a pixel-aligned font size.
    var onScaleChange: (@MainActor (CGFloat) -> Void)?

    private var currentScale: CGFloat {
        max(window?.windowScene?.screen.scale ?? traitCollection.displayScale, 1)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: TerminalContainerView, _: UITraitCollection) in
            view.refresh()
        }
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
        let height = ((bounds.height - dy) * s).rounded(.down) / s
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
