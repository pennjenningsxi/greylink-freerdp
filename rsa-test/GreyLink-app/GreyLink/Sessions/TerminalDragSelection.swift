// Copyright © 2026 GreyXI LLC. All rights reserved.

import UIKit
import SwiftTerm

/// Traditional drag selection directly in the terminal:
///
/// * **Finger or Apple Pencil:** hold for a moment, then drag across the text without lifting.
///   A swipe that starts moving straight away still scrolls.
/// * **Mouse or trackpad:** click and drag.
///
/// The selection is highlighted over the text. Dragging past the top or bottom edge scrolls.
/// When you let go, a menu offers Copy, Paste to Terminal and Select All. Tapping elsewhere
/// clears the selection; ⌘C copies it.
///
/// SwiftTerm 1.2 keeps its own selection internal, so GreyLink draws this one itself, using the
/// same cell size SwiftTerm uses (the width of "W" by the font's line height), and reads the
/// text with SwiftTerm's public `getText`, which rejoins lines that only wrapped at the edge.
@MainActor
final class TerminalDragSelection: NSObject, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
    private weak var terminalView: TerminalView?
    private let onPaste: (String) -> Void
    private let macros: () -> [TerminalMacro]
    /// A hold that ended without dragging shows Paste (and macros) at this point instead of a selection.
    private var pasteMenuPoint: CGPoint?
    private var dragged = false

    private let highlight = CAShapeLayer()
    private var editMenu: UIEditMenuInteraction?
    private var anchor: Position?
    private var head: Position?
    private var lastDragPoint: CGPoint = .zero
    private var autoScrollTimer: Timer?

    var hasSelection: Bool { anchor != nil && head != nil }

    init(terminalView: TerminalView, onPaste: @escaping (String) -> Void,
         macros: @escaping () -> [TerminalMacro]) {
        self.terminalView = terminalView
        self.onPaste = onPaste
        self.macros = macros
        super.init()
        install(on: terminalView)
    }

    // MARK: - Setup

    private func install(on view: TerminalView) {
        highlight.fillColor = UIColor(red: 0.40, green: 0.60, blue: 1.0, alpha: 0.45).cgColor
        highlight.zPosition = 50
        highlight.actions = ["path": NSNull(), "hidden": NSNull()]
        view.layer.addSublayer(highlight)

        // SwiftTerm's own long press (0.7 s) pops up a small menu; the drag selection replaces it.
        for g in view.gestureRecognizers ?? [] where g is UILongPressGestureRecognizer {
            g.isEnabled = false
        }

        let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
        press.minimumPressDuration = 0.3
        press.allowableMovement = 20      // a steady hold can wobble a little without being cancelled
        press.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                   NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        press.delegate = self
        view.addGestureRecognizer(press)
        // Scrolling waits until the hold has clearly not happened (the finger moved first),
        // so a hold always becomes a selection instead of being taken over by the scroll.
        view.panGestureRecognizer.require(toFail: press)

        let mouseDrag = UIPanGestureRecognizer(target: self, action: #selector(handleMouseDrag(_:)))
        mouseDrag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        mouseDrag.delegate = self
        view.addGestureRecognizer(mouseDrag)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        // A hold that ends without moving must not also count as a tap (which would clear the
        // selection or move the cursor). Quick taps aren't delayed: lifting early fails the hold.
        for g in view.gestureRecognizers ?? [] where g is UITapGestureRecognizer {
            g.require(toFail: press)
        }

        let menu = UIEditMenuInteraction(delegate: self)
        view.addInteraction(menu)
        editMenu = menu
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The clearing tap must not block SwiftTerm's own taps (focus, cursor, mouse reporting).
        g is UITapGestureRecognizer || other is UITapGestureRecognizer
    }

    // MARK: - Geometry

    private var cellSize: CGSize {
        guard let font = terminalView?.font else { return CGSize(width: 8, height: 16) }
        let width = ("W" as NSString).size(withAttributes: [.font: font]).width
        let height = ceil(font.ascender - font.descender + font.leading)
        return CGSize(width: max(1, width), height: max(1, height))
    }

    private var totalRows: Int {
        guard let view = terminalView else { return 0 }
        return max(1, Int((view.contentSize.height / cellSize.height).rounded()))
    }

    /// The buffer cell under a point in the terminal view's own (scrolling) coordinates.
    private func cell(at point: CGPoint) -> Position {
        guard let view = terminalView else { return Position(col: 0, row: 0) }
        let cols = view.getTerminal().cols
        let col = Int(point.x / cellSize.width)
        let row = Int(point.y / cellSize.height)
        return Position(col: min(max(0, col), cols - 1), row: min(max(0, row), totalRows - 1))
    }

    /// Start and end in reading order.
    private var ordered: (start: Position, end: Position)? {
        guard let a = anchor, let h = head else { return nil }
        if a.row < h.row || (a.row == h.row && a.col <= h.col) { return (a, h) }
        return (h, a)
    }

    private var selectionRect: CGRect {
        guard let (s, e) = ordered, let view = terminalView else { return .zero }
        let c = cellSize
        let cols = CGFloat(view.getTerminal().cols)
        if s.row == e.row {
            return CGRect(x: CGFloat(s.col) * c.width, y: CGFloat(s.row) * c.height,
                          width: CGFloat(e.col - s.col + 1) * c.width, height: c.height)
        }
        return CGRect(x: 0, y: CGFloat(s.row) * c.height, width: cols * c.width,
                      height: CGFloat(e.row - s.row + 1) * c.height)
    }

    private func redraw() {
        guard let (s, e) = ordered, let view = terminalView else {
            highlight.path = nil
            highlight.isHidden = true
            return
        }
        let c = cellSize
        let cols = view.getTerminal().cols
        let path = UIBezierPath()
        for row in s.row...e.row {
            let from = row == s.row ? s.col : 0
            let to = row == e.row ? e.col : cols - 1
            path.append(UIBezierPath(rect: CGRect(x: CGFloat(from) * c.width, y: CGFloat(row) * c.height,
                                                  width: CGFloat(to - from + 1) * c.width, height: c.height)))
        }
        highlight.path = path.cgPath
        highlight.isHidden = false
    }

    // MARK: - Selection

    var selectedText: String {
        guard let (s, e) = ordered, let view = terminalView else { return "" }
        var text = view.getTerminal().getText(start: s, end: Position(col: e.col + 1, row: e.row))
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    func clear() {
        pasteMenuPoint = nil
        anchor = nil
        head = nil
        stopAutoScroll()
        editMenu?.dismissMenu()
        redraw()
    }

    func copyToClipboard() {
        let text = selectedText
        if !text.isEmpty { UIPasteboard.general.string = text }
        clear()
    }

    private func selectAll() {
        guard let view = terminalView else { return }
        anchor = Position(col: 0, row: 0)
        head = Position(col: view.getTerminal().cols - 1, row: totalRows - 1)
        redraw()
        showMenu()
    }

    private func begin(at point: CGPoint) {
        editMenu?.dismissMenu()
        pasteMenuPoint = nil
        dragged = false
        let p = cell(at: point)
        anchor = p
        head = p
        lastDragPoint = point
        redraw()
    }

    private func extend(to point: CGPoint) {
        guard anchor != nil else { return }
        lastDragPoint = point
        head = cell(at: point)
        if head != anchor { dragged = true }
        redraw()
        updateAutoScroll()
    }

    private func finish() {
        stopAutoScroll()
        guard hasSelection else { return }
        if dragged {
            showMenu()
        } else {
            // Hold without dragging: offer Paste and the macros here, like iOS text fields.
            let point = lastDragPoint
            clear()
            pasteMenuPoint = point
            editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
        }
    }

    private func showMenu() {
        guard let view = terminalView, hasSelection else { return }
        let r = selectionRect
        let point = CGPoint(x: r.midX, y: max(r.minY, view.contentOffset.y + 4))
        editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    // MARK: - Gestures

    @objc private func handlePress(_ g: UILongPressGestureRecognizer) {
        guard let view = terminalView else { return }
        let point = g.location(in: view)
        switch g.state {
        case .began:
            view.isScrollEnabled = false            // the finger now selects instead of scrolling
            UISelectionFeedbackGenerator().selectionChanged()
            begin(at: point)
        case .changed:
            extend(to: point)
        case .ended:
            view.isScrollEnabled = true
            finish()
        case .cancelled, .failed:
            view.isScrollEnabled = true
            stopAutoScroll()
        default:
            break
        }
    }

    @objc private func handleMouseDrag(_ g: UIPanGestureRecognizer) {
        guard let view = terminalView else { return }
        let point = g.location(in: view)
        switch g.state {
        case .began:
            // Start where the button went down, not where the drag was recognized.
            let t = g.translation(in: view)
            begin(at: CGPoint(x: point.x - t.x, y: point.y - t.y))
            extend(to: point)
        case .changed:
            extend(to: point)
        case .ended:
            finish()
        case .cancelled, .failed:
            stopAutoScroll()
        default:
            break
        }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if hasSelection { clear() }
    }

    // MARK: - Auto-scroll while dragging past the edge

    private func updateAutoScroll() {
        guard let view = terminalView else { return }
        let visibleY = lastDragPoint.y - view.contentOffset.y
        let edge = cellSize.height
        if visibleY < edge || visibleY > view.bounds.height - edge {
            guard autoScrollTimer == nil else { return }
            autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autoScrollStep() }
            }
        } else {
            stopAutoScroll()
        }
    }

    private func autoScrollStep() {
        guard let view = terminalView, anchor != nil else { stopAutoScroll(); return }
        let visibleY = lastDragPoint.y - view.contentOffset.y
        let step = cellSize.height * (visibleY < 0 || visibleY > view.bounds.height ? 2 : 1)
        let maxY = max(0, view.contentSize.height - view.bounds.height)
        var y = view.contentOffset.y
        if visibleY < cellSize.height { y = max(0, y - step) } else { y = min(maxY, y + step) }
        guard y != view.contentOffset.y else { return }
        let delta = y - view.contentOffset.y
        view.contentOffset.y = y
        lastDragPoint.y += delta
        head = cell(at: lastDragPoint)
        redraw()
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
    }

    // MARK: - Menu

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        if pasteMenuPoint != nil {
            let items = pasteActions()
            return items.isEmpty ? nil : UIMenu(children: items)
        }
        guard hasSelection else { return nil }
        let copy = UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.copyToClipboard()
        }
        let paste = UIAction(title: "Paste to Terminal", image: UIImage(systemName: "arrow.down.doc")) { [weak self] _ in
            guard let self else { return }
            let text = self.selectedText
            self.clear()
            self.onPaste(text)
        }
        let all = UIAction(title: "Select All", image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in
            self?.selectAll()
        }
        return UIMenu(children: [copy, paste, all] + pasteActions())
    }

    /// Paste from the clipboard, then one item per macro.
    private func pasteActions() -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if UIPasteboard.general.hasStrings {
            items.append(UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                guard let self, let text = UIPasteboard.general.string else { return }
                self.clear()
                self.onPaste(text)
            })
        }
        for macro in macros() {
            items.append(UIAction(title: macro.menuTitle, image: UIImage(systemName: macro.systemImage)) { [weak self] _ in
                self?.clear()
                self?.onPaste(macro.text)
            })
        }
        return items
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        guard let view = terminalView else { return .null }
        if let p = pasteMenuPoint { return CGRect(x: p.x - 1, y: p.y - 1, width: 2, height: 2) }
        let visible = CGRect(origin: view.contentOffset, size: view.bounds.size)
        let r = selectionRect.intersection(visible)
        return r.isNull ? .null : r
    }
}
