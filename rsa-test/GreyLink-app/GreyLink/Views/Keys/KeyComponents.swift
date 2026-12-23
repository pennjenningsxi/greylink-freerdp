// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// Shows a public key with Copy and Share actions.
struct PublicKeyCard: View {
    let key: SSHKeyItem
    var compact = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !compact {
                HStack {
                    Label(key.typeDisplay, systemImage: "key.viewfinder").font(.subheadline.weight(.medium))
                    Spacer()
                    Text(key.fingerprint)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Text(key.publicKeyLine)
                .font(.system(.caption2, design: .monospaced))
                .lineLimit(compact ? 2 : nil)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 12) {
                Button {
                    copyPublicKey(key)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy Public Key", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                ShareLink(item: key.publicKeyLine,
                          subject: Text("SSH public key: \(key.name)"),
                          message: Text("Add this line to ~/.ssh/authorized_keys")) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
    }
}

/// Copies a public key line to the clipboard.
@MainActor
func copyPublicKey(_ key: SSHKeyItem) {
    UIPasteboard.general.string = key.publicKeyLine
}

/// Form rows for choosing a library key, creating one, and copying its public key.
/// Used by the connection editor and the login editor.
struct SSHKeyPickerRows: View {
    @EnvironmentObject private var keys: SSHKeyStore
    @Binding var selection: UUID?
    var noneLabel: String

    @State private var generating = false
    @State private var importing = false

    var body: some View {
        Picker("SSH Key", selection: $selection) {
            Text(noneLabel).tag(UUID?.none)
            ForEach(keys.sorted) { key in
                Text("\(key.name) · \(key.typeDisplay)").tag(UUID?.some(key.id))
            }
        }
        if let key = keys.key(id: selection) {
            PublicKeyCard(key: key, compact: true)
        }
        Button { generating = true } label: {
            Label("Generate New Key…", systemImage: "wand.and.stars")
        }
        .sheet(isPresented: $generating) {
            SSHKeyGenerateView { selection = $0.id }
        }
        Button { importing = true } label: {
            Label("Paste or Import Key…", systemImage: "doc.on.clipboard")
        }
        .sheet(isPresented: $importing) {
            SSHKeyImportView(initialText: "") { selection = $0.id }
        }
    }
}
