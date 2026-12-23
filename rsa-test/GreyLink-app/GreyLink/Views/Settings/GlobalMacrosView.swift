// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// Settings › Global Macros: five named macros offered in every SSH session's paste menus,
/// below the connection's own macros. Menus show only the name.
struct GlobalMacrosView: View {
    @EnvironmentObject private var store: GlobalMacroStore
    @State private var drafts: [GlobalMacro] = []

    var body: some View {
        Form {
            ForEach($drafts) { $macro in
                Section {
                    TextField("Name (shown in menus)", text: $macro.name)
                    TextField("Text to paste", text: $macro.text, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1...6)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Label("Global Macro \(macro.slot)", systemImage: "\(macro.slot).circle")
                }
            }
            Section {
            } footer: {
                Text("Global macros appear in every SSH session wherever Paste does, below the connection's own macros. Only the name is shown. End the text with a new line (Return) to run it as a command when pasted. A macro with no text is hidden.")
            }
        }
        .navigationTitle("Global Macros")
        .onAppear { drafts = store.macros }
        .onDisappear(perform: save)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in save() }
    }

    private func save() {
        for d in drafts {
            guard let current = store.macros.first(where: { $0.slot == d.slot }), current != d else { continue }
            store.update(slot: d.slot, name: d.name, text: d.text)
        }
    }
}
