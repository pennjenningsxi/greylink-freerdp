// Copyright © 2026 GreyXI LLC. All rights reserved.

import UIKit
import SwiftTerm

/// The terminal's top key row (Esc, Ctrl, Tab, ~ | / -, arrows), pinned to the bottom of the
/// SSH screen while the iOS keyboard is hidden. When the keyboard is showing, SwiftTerm's own
/// row sits on top of it instead, so this one hides.
///
/// * Arrows repeat while held and follow the terminal's cursor-key mode (as vim and less expect).
/// * Ctrl brings up the keyboard with Ctrl armed for the next key (e.g. Ctrl, then C).
/// * The keyboard button shows the iOS keyboard.
final class TerminalKeyRow: UIView {
    var send: (([UInt8]) -> Void)?
    var applicationCursor: (() -> Bool)?
    var showKeyboard: ((_ withControl: Bool) -> Void)?

    static var height: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 40 : 48 }

    private let stack = UIStackView()
    private var repeatTimer: Timer?
    private var repeatDelay: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.13, alpha: 1)
        let top = UIView()
        top.backgroundColor = UIColor(white: 0.3, alpha: 1)
        top.translatesAutoresizingMaskIntoConstraints = false
        addSubview(top)

        stack.axis = .horizontal
        stack.spacing = 5
        stack.distribution = .fillProportionally
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: leadingAnchor),
            top.trailingAnchor.constraint(equalTo: trailingAnchor),
            top.topAnchor.constraint(equalTo: topAnchor),
            top.heightAnchor.constraint(equalToConstant: 0.5),
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -5),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])

        add(title: "esc", label: "Escape") { [weak self] in self?.send?([0x1b]) }
        add(title: "ctrl", label: "Control") { [weak self] in self?.showKeyboard?(true) }
        add(icon: "arrow.right.to.line.compact", label: "Tab") { [weak self] in self?.send?([0x09]) }
        for ch in ["~", "|", "/", "-"] {
            add(title: ch, label: ch, weight: 0.8) { [weak self] in self?.send?(Array(ch.utf8)) }
        }
        addArrow("arrow.left", label: "Left", app: EscapeSequences.moveLeftApp, normal: EscapeSequences.moveLeftNormal)
        addArrow("arrow.up", label: "Up", app: EscapeSequences.moveUpApp, normal: EscapeSequences.moveUpNormal)
        addArrow("arrow.down", label: "Down", app: EscapeSequences.moveDownApp, normal: EscapeSequences.moveDownNormal)
        addArrow("arrow.right", label: "Right", app: EscapeSequences.moveRightApp, normal: EscapeSequences.moveRightNormal)
        add(icon: "keyboard", label: "Show Keyboard") { [weak self] in self?.showKeyboard?(false) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Buttons

    private func makeButton(title: String?, icon: String?, label: String, weight: CGFloat) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = UIColor(white: 0.32, alpha: 1)
        config.baseForegroundColor = .white
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
        if let title {
            config.attributedTitle = AttributedString(title, attributes: AttributeContainer([
                .font: UIFont.systemFont(ofSize: title.count > 1 ? 14 : 17, weight: .medium)]))
        }
        if let icon {
            config.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        }
        let b = UIButton(configuration: config)
        b.accessibilityLabel = label
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 26 * weight).isActive = true
        stack.addArrangedSubview(b)
        return b
    }

    private func add(title: String? = nil, icon: String? = nil, label: String, weight: CGFloat = 1,
                     action: @escaping () -> Void) {
        let b = makeButton(title: title, icon: icon, label: label, weight: weight)
        b.addAction(UIAction { _ in
            UIDevice.current.playInputClick()
            action()
        }, for: .touchUpInside)
    }

    /// Arrows send on touch-down and repeat while held.
    private func addArrow(_ icon: String, label: String, app: [UInt8], normal: [UInt8]) {
        let b = makeButton(title: nil, icon: icon, label: label, weight: 1)
        let fire: () -> Void = { [weak self] in
            guard let self else { return }
            self.send?((self.applicationCursor?() ?? false) ? app : normal)
        }
        b.addAction(UIAction { [weak self] _ in
            fire()
            self?.startRepeat(fire)
        }, for: .touchDown)
        for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit] {
            b.addAction(UIAction { [weak self] _ in self?.stopRepeat() }, for: event)
        }
    }

    private func startRepeat(_ fire: @escaping () -> Void) {
        stopRepeat()
        let delay = DispatchWorkItem { [weak self] in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in fire() }
        }
        repeatDelay = delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: delay)
    }

    private func stopRepeat() {
        repeatDelay?.cancel()
        repeatDelay = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopRepeat() }
    }
}

extension TerminalKeyRow: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
