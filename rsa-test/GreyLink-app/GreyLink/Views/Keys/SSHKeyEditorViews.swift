// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI
import UniformTypeIdentifiers

/// Generates a new key pair, then shows the public key ready to copy.
struct SSHKeyGenerateView: View {
    @EnvironmentObject private var keys: SSHKeyStore
    @Environment(\.dismiss) private var dismiss
    var onCreated: ((SSHKeyItem) -> Void)?

    @State private var name = ""
    @State private var type: SSHKeyType = .ed25519
    @State private var comment = ""
    @State private var created: SSHKeyItem?
    @State private var error: String?
    @State private var generating = false

    init(onCreated: ((SSHKeyItem) -> Void)? = nil) {
        self.onCreated = onCreated
    }

    var body: some View {
        NavigationStack {
            Form {
                if let created {
                    Section {
                        Label("“\(created.name)” created", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }
                    Section {
                        PublicKeyCard(key: created)
                    } header: {
                        Text("Public Key")
                    } footer: {
                        Text("Add this line to ~/.ssh/authorized_keys on each server, or use Install on Server from the key's page in SSH Keys.")
                    }
                } else {
                    Section {
                        TextField("Name (e.g. iPhone Duo)", text: $name)
                        Picker("Type", selection: $type) {
                            ForEach(SSHKeyType.allCases) { Text($0.displayName).tag($0) }
                        }
                        TextField("Comment", text: $comment)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("Key")
                    } footer: {
                        if let note = type.note { Text(note) }
                    }
                    if generating {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Generating key…").foregroundStyle(Theme.secondaryText)
                        }
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(created == nil ? "New SSH Key" : "Key Ready")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if created == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Generate", action: generate).disabled(generating)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .onAppear {
                if name.isEmpty { name = keys.uniqueName("GreyLink Key") }
                if comment.isEmpty { comment = "greylink-\(Self.dateStamp())" }
            }
        }
    }

    private func generate() {
        generating = true
        error = nil
        Task {
            defer { generating = false }
            do {
                let item = try await keys.generate(name: name, type: type,
                                                   comment: comment.trimmingCharacters(in: .whitespaces))
                created = item
                onCreated?(item)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private static func dateStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}

/// Adds an existing private key by pasting it or choosing a file.
struct SSHKeyImportView: View {
    @EnvironmentObject private var keys: SSHKeyStore
    @Environment(\.dismiss) private var dismiss
    var onCreated: ((SSHKeyItem) -> Void)?

    @State private var name = ""
    @State private var text: String
    @State private var choosingFile = false
    @State private var error: String?

    init(initialText: String, onCreated: ((SSHKeyItem) -> Void)? = nil) {
        _text = State(initialValue: initialText.contains("PRIVATE KEY") ? initialText : "")
        self.onCreated = onCreated
    }

    /// Live check of the pasted text.
    private var preview: Result<String, Error>? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        do {
            _ = try SSHKeys.parsePrivateKey(t)
            return .success(SSHKeys.publicKeyLine(forPrivateKey: t) ?? "")
        } catch {
            return .failure(error)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name (e.g. Work laptop key)", text: $name)
                }
                Section {
                    TextEditor(text: $text)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 160)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("-----BEGIN OPENSSH PRIVATE KEY-----")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(Theme.secondaryText)
                                    .padding(.top, 8).padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }
                    Button {
                        text = UIPasteboard.general.string ?? ""
                    } label: { Label("Paste from Clipboard", systemImage: "doc.on.clipboard") }
                    Button { choosingFile = true } label: {
                        Label("Choose Key File…", systemImage: "doc.badge.plus")
                    }
                } header: {
                    Text("Private Key")
                } footer: {
                    Text("Ed25519, ECDSA and RSA (2048 bits or more) keys in OpenSSH or PEM format, without a passphrase.")
                }

                switch preview {
                case .success(let line):
                    Section("Detected") {
                        Label(SSHKeyType.displayName(forOpenSSHType: String(line.split(separator: " ").first ?? "")),
                              systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(KnownHostsStore.fingerprint(of: line))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(Theme.secondaryText)
                        if let note = SSHKeys.rsaNote(publicKeyLine: line) {
                            Label(note, systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                case .failure(let e):
                    Section {
                        Label(e.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                case .none:
                    EmptyView()
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            }
            .navigationTitle("Add SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!isValid)
                }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data, .text, .item]) { result in
                if case .success(let url) = result {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let t = try? String(contentsOf: url, encoding: .utf8) {
                        text = t
                        if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
                    } else {
                        error = "That file isn't a text private key."
                    }
                }
            }
            .onAppear {
                if name.isEmpty { name = keys.uniqueName("Imported Key") }
            }
        }
    }

    private var isValid: Bool {
        if case .success = preview { return true }
        return false
    }

    private func save() {
        do {
            let item = try keys.importKey(name: name, privateKeyText: text, comment: name.replacingOccurrences(of: " ", with: "-"))
            onCreated?(item)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
