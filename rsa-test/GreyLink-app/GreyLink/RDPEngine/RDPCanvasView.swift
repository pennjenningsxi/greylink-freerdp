// Copyright © 2026 GreyXI LLC. All rights reserved.

import UIKit

/// Shows the remote desktop and turns touch, trackpad / mouse and keyboard input
/// into RDP input events.
///
/// Pointer: a visible arrow, moved by a finger (like a trackpad), the Apple Pencil
///         (jumps to the tip) or a mouse / trackpad. Tap = click, tap-tap = double-click,
///         tap then hold = long press (move to drag). Two-finger tap = right-click,
///         two-finger drag = scroll (or pan when zoomed), pinch = zoom.
/// Keyboard: software keyboard (with an Esc/Tab/Ctrl/Alt/Win/arrows bar) and hardware
///         keyboards, sent as real scancodes.
final class RDPCanvasView: UIView, UIKeyInput, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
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
        layer.addSublayer(cursorLayer)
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
            let old = desktopSize
            desktopSize = size
            if old.width > 0, old.height > 0 {
                pointer = CGPoint(x: pointer.x / old.width * size.width, y: pointer.y / old.height * size.height)
            } else {
                pointer = CGPoint(x: size.width / 2, y: size.height / 2)
                pointerPlaced = true
            }
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clampPan()
        imageLayer.frame = displayedRect
        updateCursor()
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

    /// Hide the iPad's own pointer over the desktop: GreyLink draws the remote pointer itself.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        .hidden()
    }

    func resetZoom() {
        zoom = 1
        panOffset = .zero
        setNeedsLayout()
    }

    // MARK: - Pointer input
    //
    // A visible pointer, driven like a laptop trackpad:
    //   Finger  — slide to move the pointer (relative, like a trackpad).
    //   Pencil  — the pointer jumps to the pencil tip (absolute).
    //   Mouse / trackpad — the pointer follows it; its buttons press the remote buttons directly.
    // For finger and pencil:
    //   tap anywhere            = click at the pointer
    //   tap, tap                = double-click
    //   tap, then touch and hold still = long press (left button held; move to drag, lift to release)
    //   two-finger tap          = right-click · two-finger drag = scroll (pan when zoomed) · pinch = zoom

    /// Where the remote pointer is, in desktop pixels.
    private var pointer: CGPoint = .zero
    private var pointerPlaced = false
    private let cursorLayer = RDPCanvasView.makeCursorLayer()

    private static let tapSlopFinger: CGFloat = 10
    private static let tapSlopPencil: CGFloat = 6
    private static let maxTapDuration: TimeInterval = 0.6
    private static let doubleTapInterval: TimeInterval = 0.35
    private static let holdDuration: TimeInterval = 0.5

    private struct TouchTrack {
        let touch: UITouch
        let isPencil: Bool
        let startLocation: CGPoint
        let startTime: TimeInterval
        let followsTap: Bool       // began right after a tap: a double-click or long press
        var lastLocation: CGPoint
        var moved = false          // went past the tap slop: it's a pointer move, not a tap
        var holding = false        // long press: left button is down
        var dragged = false
    }
    private var track: TouchTrack?
    private var lastTap: (time: TimeInterval, location: CGPoint)?
    private var mouseButtons: [ObjectIdentifier: Int] = [:]

    private func installGestures() {
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []           // trackpad / mouse-wheel scrolling only
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))

        for g in [twoFingerTap, twoFingerPan, scroll, pinch, hover] as [UIGestureRecognizer] {
            g.delegate = self
            g.delaysTouchesEnded = false        // taps click immediately
            addGestureRecognizer(g)
        }
        isMultipleTouchEnabled = true
        addInteraction(UIPointerInteraction(delegate: self))
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Pinch and two-finger pan work together (zoom while moving).
        (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
            || (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
            || g is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer
    }

    // MARK: Touches (finger, pencil, mouse buttons)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        var other = Set<UITouch>()
        for t in touches {
            switch t.type {
            case .indirectPointer: mouseDown(t, event: event)
            case .direct, .pencil: beginTrack(t, event: event)
            default: other.insert(t)
            }
        }
        if !other.isEmpty { super.touchesBegan(other, with: event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .indirectPointer {
                movePointer(toView: t.location(in: self))
            } else if let tr = track, t === tr.touch {
                if fingerCount(event) > 1 { abortTrack(); continue }
                moveTrack(t)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .indirectPointer { mouseUp(t, cancelled: false) }
            else if let tr = track, t === tr.touch { endTrack(t) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if t.type == .indirectPointer { mouseUp(t, cancelled: true) }
            else if let tr = track, t === tr.touch { abortTrack() }
        }
    }

    private func fingerCount(_ event: UIEvent?) -> Int {
        event?.allTouches?.filter { ($0.type == .direct || $0.type == .pencil) && $0.phase != .ended && $0.phase != .cancelled }.count ?? 1
    }

    private func beginTrack(_ t: UITouch, event: UIEvent?) {
        // A second finger means a two-finger gesture (right-click, scroll, zoom), never a click.
        if track != nil || fingerCount(event) > 1 { abortTrack(); return }
        let loc = t.location(in: self)
        let pencil = t.type == .pencil
        var follows = false
        if let last = lastTap, t.timestamp - last.time < Self.doubleTapInterval,
           hypot(loc.x - last.location.x, loc.y - last.location.y) < (pencil ? 40 : 90) {
            follows = true
        }
        track = TouchTrack(touch: t, isPencil: pencil, startLocation: loc, startTime: t.timestamp,
                           followsTap: follows, lastLocation: loc)
        // The second tap of a double-click stays where the first one clicked:
        // Windows only counts a double-click if both land within a few pixels.
        if pencil && !follows { movePointer(toView: loc) }
        if follows { perform(#selector(beginHold), with: nil, afterDelay: Self.holdDuration) }
    }

    private func moveTrack(_ t: UITouch) {
        guard var tr = track else { return }
        let loc = t.location(in: self)
        let slop = tr.isPencil ? Self.tapSlopPencil : Self.tapSlopFinger
        if !tr.moved, !tr.holding, hypot(loc.x - tr.startLocation.x, loc.y - tr.startLocation.y) > slop {
            tr.moved = true
            cancelHold()
        }
        if tr.moved || tr.holding {
            if tr.holding { tr.dragged = true }
            if tr.isPencil {
                movePointer(toView: loc)
            } else {
                movePointer(byView: CGPoint(x: loc.x - tr.lastLocation.x, y: loc.y - tr.lastLocation.y))
            }
        }
        tr.lastLocation = loc
        track = tr
    }

    private func endTrack(_ t: UITouch) {
        guard let tr = track else { return }
        cancelHold()
        track = nil
        if tr.holding {
            releaseHold(tr)
            lastTap = nil
            return
        }
        guard !tr.moved, t.timestamp - tr.startTime < Self.maxTapDuration else { return }
        becomeFirstResponderIfNeeded()
        if tr.isPencil && !tr.followsTap { movePointer(toView: tr.lastLocation) }
        click(button: GL_PTR_BUTTON1, name: tr.followsTap ? "DoubleClick" : "Click")
        // After a double-click, start over (a third tap is a plain click).
        lastTap = tr.followsTap ? nil : (t.timestamp, tr.lastLocation)
    }

    private func abortTrack() {
        cancelHold()
        if let tr = track, tr.holding { releaseHold(tr) }
        track = nil
        lastTap = nil
    }

    private func cancelHold() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(beginHold), object: nil)
    }

    /// Tap, then touch and hold still: press and keep holding the left button.
    @objc private func beginHold() {
        guard var tr = track, !tr.moved, !tr.holding else { return }
        tr.holding = true
        track = tr
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        engine?.mouse(GL_PTR_DOWN | GL_PTR_BUTTON1, x: Int(pointer.x), y: Int(pointer.y))
        setCursorPressed(true)
    }

    private func releaseHold(_ tr: TouchTrack) {
        engine?.mouse(GL_PTR_BUTTON1, x: Int(pointer.x), y: Int(pointer.y))
        setCursorPressed(false)
        onInputToken?("\(tr.dragged ? "Drag to" : "LongPress") \(Int(pointer.x)),\(Int(pointer.y))")
    }

    // Mouse / trackpad buttons press and release the remote buttons directly.
    private func mouseDown(_ t: UITouch, event: UIEvent?) {
        let mask = event?.buttonMask ?? .primary
        let button = mask.contains(.secondary) ? GL_PTR_BUTTON2
            : (mask.contains(.button(3)) ? GL_PTR_BUTTON3 : GL_PTR_BUTTON1)
        if button == GL_PTR_BUTTON1 { becomeFirstResponderIfNeeded() }
        movePointer(toView: t.location(in: self))
        mouseButtons[ObjectIdentifier(t)] = button
        engine?.mouse(GL_PTR_DOWN | button, x: Int(pointer.x), y: Int(pointer.y))
        setCursorPressed(true)
    }

    private func mouseUp(_ t: UITouch, cancelled: Bool) {
        guard let button = mouseButtons.removeValue(forKey: ObjectIdentifier(t)) else { return }
        if !cancelled { movePointer(toView: t.location(in: self)) }
        engine?.mouse(button, x: Int(pointer.x), y: Int(pointer.y))
        setCursorPressed(!mouseButtons.isEmpty)
        let name = button == GL_PTR_BUTTON2 ? "RightClick" : (button == GL_PTR_BUTTON3 ? "MiddleClick" : "Click")
        onInputToken?("\(name) \(Int(pointer.x)),\(Int(pointer.y))")
    }

    // MARK: Pointer movement and clicks

    private func click(button: Int, name: String) {
        let x = Int(pointer.x), y = Int(pointer.y)
        engine?.mouse(GL_PTR_MOVE, x: x, y: y)
        engine?.mouse(GL_PTR_DOWN | button, x: x, y: y)
        engine?.mouse(button, x: x, y: y)
        flashCursor()
        onInputToken?("\(name) \(x),\(y)")
    }

    /// Absolute: pencil, mouse and hover put the pointer where they are.
    private func movePointer(toView p: CGPoint) {
        guard desktopSize.width > 0 else { return }
        setPointer(desktopPoint(p))
    }

    /// Relative: a finger slides the pointer like a trackpad, a little faster when moving quickly.
    private func movePointer(byView d: CGPoint) {
        let r = displayedRect
        guard desktopSize.width > 0, r.width > 0 else { return }
        let speed = hypot(d.x, d.y)
        let accel = 1.0 + min(1.5, speed / 25)
        let scale = desktopSize.width / r.width * accel
        setPointer(CGPoint(x: pointer.x + d.x * scale, y: pointer.y + d.y * scale))
        keepPointerVisible()
    }

    private func setPointer(_ p: CGPoint) {
        pointer = CGPoint(x: min(desktopSize.width - 1, max(0, p.x)), y: min(desktopSize.height - 1, max(0, p.y)))
        pointerPlaced = true
        engine?.mouse(GL_PTR_MOVE, x: Int(pointer.x), y: Int(pointer.y))
        updateCursor()
    }

    /// The pointer's position in this view.
    private func viewPoint(forDesktop p: CGPoint) -> CGPoint {
        let r = displayedRect
        guard desktopSize.width > 0, desktopSize.height > 0 else { return .zero }
        return CGPoint(x: r.minX + p.x / desktopSize.width * r.width,
                       y: r.minY + p.y / desktopSize.height * r.height)
    }

    /// When zoomed in, scroll the view so a finger-driven pointer never leaves the screen.
    private func keepPointerVisible() {
        guard zoom > 1.01 else { return }
        let v = viewPoint(forDesktop: pointer)
        let inset = bounds.insetBy(dx: 40, dy: 40)
        var dx: CGFloat = 0, dy: CGFloat = 0
        if v.x < inset.minX { dx = inset.minX - v.x } else if v.x > inset.maxX { dx = inset.maxX - v.x }
        if v.y < inset.minY { dy = inset.minY - v.y } else if v.y > inset.maxY { dy = inset.maxY - v.y }
        guard dx != 0 || dy != 0 else { return }
        panOffset.x += dx
        panOffset.y += dy
        clampPan()
        imageLayer.frame = displayedRect
        updateCursor()
    }

    // MARK: Cursor drawing

    private static func makeCursorLayer() -> CAShapeLayer {
        let arrow = UIBezierPath()
        arrow.move(to: .zero)
        arrow.addLine(to: CGPoint(x: 0, y: 18))
        arrow.addLine(to: CGPoint(x: 4.5, y: 13.8))
        arrow.addLine(to: CGPoint(x: 7.6, y: 20.6))
        arrow.addLine(to: CGPoint(x: 10.6, y: 19.3))
        arrow.addLine(to: CGPoint(x: 7.6, y: 12.6))
        arrow.addLine(to: CGPoint(x: 13.2, y: 12.6))
        arrow.close()
        let layer = CAShapeLayer()
        layer.path = arrow.cgPath
        layer.fillColor = UIColor.white.cgColor
        layer.strokeColor = UIColor.black.cgColor
        layer.lineWidth = 1.2
        layer.lineJoin = .round
        layer.bounds = CGRect(x: 0, y: 0, width: 14, height: 22)
        layer.anchorPoint = .zero                // the arrow's tip is the hot spot
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 1.5
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.zPosition = 10
        layer.isHidden = true
        layer.actions = ["position": NSNull(), "hidden": NSNull(), "fillColor": NSNull(), "transform": NSNull()]
        return layer
    }

    private func updateCursor() {
        guard pointerPlaced, desktopSize.width > 0 else { cursorLayer.isHidden = true; return }
        cursorLayer.isHidden = false
        cursorLayer.position = viewPoint(forDesktop: pointer)
    }

    private func setCursorPressed(_ pressed: Bool) {
        cursorLayer.fillColor = (pressed ? UIColor(white: 0.72, alpha: 1) : UIColor.white).cgColor
        cursorLayer.setAffineTransform(pressed ? CGAffineTransform(scaleX: 0.88, y: 0.88) : .identity)
    }

    /// A brief press animation so taps are visible.
    private func flashCursor() {
        setCursorPressed(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            guard let self, self.track?.holding != true, self.mouseButtons.isEmpty else { return }
            self.setCursorPressed(false)
        }
    }

    // MARK: Two-finger gestures, wheel, zoom, hover

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        abortTrack()
        click(button: GL_PTR_BUTTON2, name: "RightClick")
    }

    @objc private func handleTwoFingerPan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if zoom > 1.01 {
            panOffset.x += t.x
            panOffset.y += t.y
            setNeedsLayout()
        } else {
            sendScroll(t.y)
        }
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        sendScroll(t.y)
    }

    /// Natural scrolling at the pointer: content follows the fingers. 120 units = one wheel notch.
    private func sendScroll(_ dy: CGFloat) {
        scrollRemainder += dy * 4
        let units = Int(scrollRemainder)
        guard units != 0 else { return }
        scrollRemainder -= CGFloat(units)
        engine?.wheel(max(-255, min(255, units)), horizontal: false, x: Int(pointer.x), y: Int(pointer.y))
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

    /// Mouse, trackpad and Apple Pencil hover move the pointer directly.
    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed, track == nil else { return }
        movePointer(toView: g.location(in: self))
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
