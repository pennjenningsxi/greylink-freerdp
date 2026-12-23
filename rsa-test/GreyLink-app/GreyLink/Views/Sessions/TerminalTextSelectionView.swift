// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI
import UIKit

/// "Select Text": the terminal's text (scrollback and screen) in a read-only iOS text view,
/// so selection works the iOS way — drag handles, magnifier, Select All, Copy, Share — and
/// can span more than one screen. Selected text can also be pasted straight back into the session.
struct TerminalTextSelectionView: View {
    let text: String
    let topLine: Int
    let fontSize: Double
    var macros: [TerminalMacro] = []
    let onPaste: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copiedAll = false

    var body: some View {
        NavigationStack {
            SelectableTerminalText(text: text, topLine: topLine, fontSize: fontSize, macros: macros) { selection in
                onPaste(selection)
                dismiss()
            }
            .background(Color.black)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Select Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIPasteboard.general.string = text
                        copiedAll = true
                    } label: {
                        Label(copiedAll ? "Copied" : "Copy All", systemImage: copiedAll ? "checkmark" : "doc.on.doc")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Touch and hold to select. Drag the handles to adjust, then Copy or Paste to Terminal.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.horizontal)
                    .background(.bar)
            }
        }
    }
}

private struct SelectableTerminalText: UIViewRepresentable {
    let text: String
    let topLine: Int
    let fontSize: Double
    let macros: [TerminalMacro]
    let onPaste: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPaste: onPaste, macros: macros) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .black
        view.textColor = UIColor(white: 0.9, alpha: 1)
        view.tintColor = UIColor(Theme.accent)
        view.font = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        view.textContainer.lineBreakMode = .byCharWrapping
        view.alwaysBounceVertical = true
        view.dataDetectorTypes = []
        view.delegate = context.coordinator
        view.text = text
        context.coordinator.scrollToTopLine(topLine, in: view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}

    final class Coordinator: NSObject, UITextViewDelegate {
        let onPaste: (String) -> Void
        let macros: [TerminalMacro]
        init(onPaste: @escaping (String) -> Void, macros: [TerminalMacro]) {
            self.onPaste = onPaste
            self.macros = macros
        }

        /// Opens at the same place the terminal was showing.
        func scrollToTopLine(_ line: Int, in view: UITextView) {
            DispatchQueue.main.async {
                view.layoutIfNeeded()
                let ns = view.text as NSString
                var location = 0
                var count = 0
                while count < line, location < ns.length {
                    let r = ns.range(of: "\n", range: NSRange(location: location, length: ns.length - location))
                    if r.location == NSNotFound { break }
                    location = r.location + 1
                    count += 1
                }
                let glyphs = view.layoutManager.glyphRange(forCharacterRange: NSRange(location: location, length: 0),
                                                           actualCharacterRange: nil)
                let rect = view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
                let maxY = max(0, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
                let y = min(max(rect.minY + view.textContainerInset.top - 8, -view.adjustedContentInset.top), maxY)
                view.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            }
        }

        /// Adds "Paste to Terminal" to the menu shown for a selection.
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard range.length > 0 else { return UIMenu(children: suggestedActions) }
            let selected = (textView.text as NSString).substring(with: range)
            let paste = UIAction(title: "Paste to Terminal", image: UIImage(systemName: "arrow.down.doc")) { [weak self] _ in
                self?.onPaste(selected)
            }
            let macroItems: [UIMenuElement] = macros.map { macro in
                UIAction(title: macro.menuTitle, image: UIImage(systemName: macro.systemImage)) { [weak self] _ in
                    self?.onPaste(macro.text)
                }
            }
            return UIMenu(children: suggestedActions + [paste] + macroItems)
        }
    }
}
