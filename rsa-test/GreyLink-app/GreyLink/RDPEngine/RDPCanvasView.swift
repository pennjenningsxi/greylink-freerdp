import UIKit

/// Shows the remote desktop and turns touch, trackpad / mouse and keyboard input
/// into RDP input events.
///
/// Touch:  tap = click · long-press or two-finger tap = right-click ·
///         drag = click-and-drag · two-finger drag = scroll (or pan when zoomed) ·
///         pinch = zoom.
/// Pointer (iPad trackpad / mouse): hover moves the remote pointer, click / secondary
///         click / scroll work as on a PC.
/// Keyboard: software keyboard (with an Esc/Tab/Ctrl/Alt/Win/arrows bar) and hardware
///         keyboards, sent as real scancodes.
final class RDPCanvasView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    weak var engine: RDPEngine?
    /// Typed text, for the session log.
    var onTypedText: (@MainActor (String) -> Void)?
    /// Named input (clicks, special keys), for the session log.
    var onInputToken: (@MainActor (String) -> Void)?

    private let imageLayer = CALayer()
    private var displayLink: CADisplayLink?
    private var desktopSize: CGSize = .zero
    private var zoom: CGFloat = 1
    private var panOffset: CGPoint = .zero
    private var pinchStartZoom: CGFloat = 1
    private var dragStart: CGPoint = .zero
    private var lastDesktopPoint: CGPoint = .zero
    private var scrollRemainder: CGFloat = 0
    private var hardwareKeysDown: Set<UInt32> = []

    // Sticky modifiers from the accessory bar.
    private var ctrlArmed = false { didSet { accessory.setActive("Ctrl", ctrlArmed) } }
    private var altArmed = false { didSet { accessory.setActive("Alt", altArmed) } }
    private var winArmed = false { didSet { accessory.setActive("Win", winArmed) } }

    private lazy var accessory = RDPKeyBar { [weak self] action in self?.handleBar(action) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer.addSublayer(imageLayer)
        installGestures()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Rendering

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
        engine?.framebuffer.markDirty()
    }

    @objc private func tick() {
        guard let image = engine?.framebuffer.takeImageIfDirty() else { return }
        let size = CGSize(width: image.width, height: image.height)
        imageLayer.contents = image
        if size != desktopSize {
            desktopSize = size
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clampPan()
        imageLayer.frame = displayedRect
    }

    /// Where the desktop image is drawn: aspect-fit, then zoomed and panned.
    private var displayedRect: CGRect {
        guard desktopSize.width > 0, desktopSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let fit = min(bounds.width / desktopSize.width, bounds.height / desktopSize.height)
        let w = desktopSize.width * fit * zoom
        let h = desktopSize.height * fit * zoom
        let scale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        let x = ((bounds.midX - w / 2 + panOffset.x) * scale).rounded() / scale
        let y = ((bounds.midY - h / 2 + panOffset.y) * scale).rounded() / scale
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func clampPan() {
        guard zoom > 1, desktopSize.width > 0 else { panOffset = .zero; return }
        let fit = min(bounds.width / desktopSize.width, bounds.height / desktopSize.height)
        let maxX = max(0, (desktopSize.width * fit * zoom - bounds.width) / 2)
        let maxY = max(0, (desktopSize.height * fit * zoom - bounds.height) / 2)
        panOffset.x = min(maxX, max(-maxX, panOffset.x))
        panOffset.y = min(maxY, max(-maxY, panOffset.y))
    }

    /// Converts a point in this view to remote desktop pixels.
    private func desktopPoint(_ p: CGPoint) -> CGPoint {
        let r = displayedRect
        guard r.width > 0, r.height > 0, desktopSize.width > 0 else { return .zero }
        let x = (p.x - r.minX) / r.width * desktopSize.width
        let y = (p.y - r.minY) / r.height * desktopSize.height
        return CGPoint(x: min(desktopSize.width - 1, max(0, x)), y: min(desktopSize.height - 1, max(0, y)))
    }

    func resetZoom() {
        zoom = 1
        panOffset = .zero
        setNeedsLayout()
    }

    // MARK: - Pointer input

    private func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        let secondary = UITapGestureRecognizer(target: self, action: #selector(handleSecondaryClick(_:)))
        secondary.buttonMaskRequired = .secondary
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleSecondaryClick(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.maximumNumberOfTouches = 1
        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []           // trackpad / mouse-wheel scrolling only
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))

        tap.require(toFail: twoFingerTap)
        for g in [tap, secondary, twoFingerTap, longPress, drag, twoFingerPan, scroll, pinch, hover] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Pinch and two-finger pan work together (zoom while moving).
        (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
            || (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
            || g is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer
    }

    private func move(to p: CGPoint) {
        lastDesktopPoint = p
        engine?.mouse(GL_PTR_MOVE, x: Int(p.x), y: Int(p.y))
    }

    private func click(at p: CGPoint, button: Int, name: String) {
        move(to: p)
        engine?.mouse(GL_PTR_DOWN | button, x: Int(p.x), y: Int(p.y))
        engine?.mouse(button, x: Int(p.x), y: Int(p.y))
        onInputToken?("\(name) \(Int(p.x)),\(Int(p.y))")
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        becomeFirstResponderIfNeeded()
        click(at: desktopPoint(g.location(in: self)), button: GL_PTR_BUTTON1, name: "Click")
    }

    @objc private func handleSecondaryClick(_ g: UITapGestureRecognizer) {
        click(at: desktopPoint(g.location(in: self)), button: GL_PTR_BUTTON2, name: "RightClick")
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        click(at: desktopPoint(g.location(in: self)), button: GL_PTR_BUTTON2, name: "RightClick")
    }

    @objc private func handleDrag(_ g: UIPanGestureRecognizer) {
        let p = desktopPoint(g.location(in: self))
        switch g.state {
        case .began:
            dragStart = p
            move(to: p)
            engine?.mouse(GL_PTR_DOWN | GL_PTR_BUTTON1, x: Int(p.x), y: Int(p.y))
        case .changed:
            move(to: p)
        case .ended, .cancelled, .failed:
            engine?.mouse(GL_PTR_BUTTON1, x: Int(p.x), y: Int(p.y))
            onInputToken?("Drag \(Int(dragStart.x)),\(Int(dragStart.y))→\(Int(p.x)),\(Int(p.y))")
        default:
            break
        }
    }

    @objc private func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if zoom > 1.01 {
            panOffset.x += t.x
            panOffset.y += t.y
            setNeedsLayout()
        } else {
            sendScroll(t.y, at: g.location(in: self))
        }
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        sendScroll(t.y, at: g.location(in: self))
    }

    /// Natural scrolling: content follows the fingers. 120 units = one wheel notch.
    private func sendScroll(_ dy: CGFloat, at location: CGPoint) {
        scrollRemainder += dy * 4
        let units = Int(scrollRemainder)
        guard units != 0 else { return }
        scrollRemainder -= CGFloat(units)
        let p = desktopPoint(location)
        engine?.wheel(max(-255, min(255, units)), horizontal: false, x: Int(p.x), y: Int(p.y))
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: pinchStartZoom = zoom
        case .changed:
            zoom = min(4, max(1, pinchStartZoom * g.scale))
            setNeedsLayout()
        default: break
        }
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        move(to: desktopPoint(g.location(in: self)))
    }

    // MARK: - Keyboard

    override var canBecomeFirstResponder: Bool { true }
    override var inputAccessoryView: UIView? { accessory }

    private func becomeFirstResponderIfNeeded() {
        if !isFirstResponder { _ = becomeFirstResponder() }
    }

    func toggleKeyboard() {
        if isFirstResponder { _ = resignFirstResponder() } else { _ = becomeFirstResponder() }
    }

    var hasText: Bool { true }

    // Plain keyboard behaviour: no autocorrect, capitalisation or smart punctuation.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .dark

    func insertText(_ text: String) {
        guard let engine else { return }
        for ch in text {
            switch ch {
            case "\n", "\r":
                engine.tap(RDPScancode.enter, modifiers: armedModifiers())
                onInputToken?("Enter")
            case "\t":
                engine.tap(RDPScancode.tab, modifiers: armedModifiers())
                onInputToken?("Tab")
            default:
                let mods = armedModifiers()
                if !mods.isEmpty, let sc = RDPScancode.fromCharacter(ch) {
                    engine.tap(sc, modifiers: mods)
                    onInputToken?(modifierNames() + String(ch).uppercased())
                } else {
                    engine.text(String(ch))
                    onTypedText?(String(ch))
                }
            }
            disarmModifiers()
        }
    }

    func deleteBackward() {
        engine?.tap(RDPScancode.backspace, modifiers: armedModifiers())
        disarmModifiers()
        onInputToken?("Backspace")
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let sc = RDPScancode.fromHID(key.keyCode.rawValue) else {
                unhandled.insert(press); continue
            }
            hardwareKeysDown.insert(sc)
            engine?.key(sc, down: true)
            logHardwareKey(key, scancode: sc)
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseHardware(presses, with: event, ended: true)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseHardware(presses, with: event, ended: false)
    }

    private func releaseHardware(_ presses: Set<UIPress>, with event: UIPressesEvent?, ended: Bool) {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let sc = RDPScancode.fromHID(key.keyCode.rawValue),
                  hardwareKeysDown.contains(sc) else { unhandled.insert(press); continue }
            hardwareKeysDown.remove(sc)
            engine?.key(sc, down: false)
        }
        guard !unhandled.isEmpty else { return }
        if ended { super.pressesEnded(unhandled, with: event) } else { super.pressesCancelled(unhandled, with: event) }
    }

    override func resignFirstResponder() -> Bool {
        // Never leave keys stuck down on the server.
        for sc in hardwareKeysDown { engine?.key(sc, down: false) }
        hardwareKeysDown.removeAll()
        return super.resignFirstResponder()
    }

    private func logHardwareKey(_ key: UIKey, scancode: UInt32) {
        switch scancode {
        case RDPScancode.enter, 0x11C: onInputToken?("Enter")
        case RDPScancode.backspace: onInputToken?("Backspace")
        case RDPScancode.tab: onInputToken?("Tab")
        case RDPScancode.escape: onInputToken?("Esc")
        case 0x1D, 0x11D, 0x2A, 0x36, 0x38, 0x138, 0x15B, 0x15C, 0x3A: break   // modifiers alone
        default:
            let ctrlOrAlt = key.modifierFlags.contains(.control) || key.modifierFlags.contains(.alternate) || key.modifierFlags.contains(.command)
            if !ctrlOrAlt, !key.characters.isEmpty, key.characters.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0xF700 }) {
                onTypedText?(key.characters)
            } else {
                var name = ""
                if key.modifierFlags.contains(.control) { name += "Ctrl-" }
                if key.modifierFlags.contains(.alternate) { name += "Alt-" }
                if key.modifierFlags.contains(.command) { name += "Win-" }
                onInputToken?(name + (key.charactersIgnoringModifiers.isEmpty ? "Key" : key.charactersIgnoringModifiers.uppercased()))
            }
        }
    }

    // MARK: - Key bar

    private func armedModifiers() -> [UInt32] {
        var m: [UInt32] = []
        if ctrlArmed { m.append(RDPScancode.leftCtrl) }
        if altArmed { m.append(RDPScancode.leftAlt) }
        if winArmed { m.append(RDPScancode.leftWin) }
        return m
    }

    private func modifierNames() -> String {
        (ctrlArmed ? "Ctrl-" : "") + (altArmed ? "Alt-" : "") + (winArmed ? "Win-" : "")
    }

    private func disarmModifiers() {
        if ctrlArmed { ctrlArmed = false }
        if altArmed { altArmed = false }
        if winArmed { winArmed = false }
    }

    private func handleBar(_ action: RDPKeyBar.Action) {
        guard let engine else { return }
        switch action {
        case .ctrl: ctrlArmed.toggle()
        case .alt: altArmed.toggle()
        case .win:
            if winArmed { winArmed = false; engine.tap(RDPScancode.leftWin); onInputToken?("Win") } else { winArmed = true }
        case .key(let sc, let name):
            engine.tap(sc, modifiers: armedModifiers())
            onInputToken?(modifierNames() + name)
            disarmModifiers()
        case .ctrlAltDel:
            sendCtrlAltDel()
        case .hideKeyboard:
            _ = resignFirstResponder()
        }
    }

    func sendCtrlAltDel() {
        engine?.tap(RDPScancode.delete, modifiers: [RDPScancode.leftCtrl, RDPScancode.leftAlt])
        onInputToken?("Ctrl-Alt-Del")
    }
}

/// The row of PC keys above the software keyboard.
final class RDPKeyBar: UIInputView {
    enum Action {
        case ctrl, alt, win, ctrlAltDel, hideKeyboard
        case key(UInt32, String)
    }

    private let handler: (Action) -> Void
    private var buttons: [String: UIButton] = [:]

    init(handler: @escaping (Action) -> Void) {
        self.handler = handler
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 48),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            stack.heightAnchor.constraint(equalToConstant: 36)
        ])
        let items: [(String, Action)] = [
            ("Esc", .key(RDPScancode.escape, "Esc")), ("Tab", .key(RDPScancode.tab, "Tab")),
            ("Ctrl", .ctrl), ("Alt", .alt), ("Win", .win),
            ("←", .key(RDPScancode.left, "Left")), ("↑", .key(RDPScancode.up, "Up")),
            ("↓", .key(RDPScancode.down, "Down")), ("→", .key(RDPScancode.right, "Right")),
            ("Del", .key(RDPScancode.delete, "Del")), ("Home", .key(RDPScancode.home, "Home")),
            ("End", .key(RDPScancode.end, "End")), ("PgUp", .key(RDPScancode.pageUp, "PgUp")),
            ("PgDn", .key(RDPScancode.pageDown, "PgDn")),
            ("F1", .key(RDPScancode.function(1), "F1")), ("F2", .key(RDPScancode.function(2), "F2")),
            ("F4", .key(RDPScancode.function(4), "F4")), ("F5", .key(RDPScancode.function(5), "F5")),
            ("F11", .key(RDPScancode.function(11), "F11")),
            ("Ctrl+Alt+Del", .ctrlAltDel), ("⌨︎↓", .hideKeyboard)
        ]
        for (title, action) in items {
            var config = UIButton.Configuration.gray()
            config.title = title
            config.cornerStyle = .medium
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                UIDevice.current.playInputClick()
                self?.handler(action)
            })
            stack.addArrangedSubview(button)
            buttons[title] = button
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setActive(_ title: String, _ active: Bool) {
        guard let button = buttons[title] else { return }
        var config = active ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.title = title
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        if active { config.baseForegroundColor = .black; config.baseBackgroundColor = UIColor(white: 0.75, alpha: 1) }
        button.configuration = config
    }
}

extension RDPKeyBar: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
