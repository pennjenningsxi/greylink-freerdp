// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// Create or edit a saved login: a username plus a password or a key from the SSH key library.
struct CredentialEditorView: View {
    @EnvironmentObject private var credentials: CredentialStore
    @EnvironmentObject private var keys: SSHKeyStore
    @Environment(\.dismiss) private var dismiss

    private let existing: Credential?
    private let onSave: ((Credential) -> Void)?

    @State private var label: String
    @State private var username: String
    @State private var method: CredentialAuthMethod
    @State private var password = ""
    @State private var revealPassword = false
    @State private var keyID: UUID?
    @State private var error: String?
    @State private var loaded = false

    init(credential: Credential?, onSave: ((Credential) -> Void)? = nil) {
        existing = credential
        self.onSave = onSave
        _label = State(initialValue: credential?.label ?? "")
        _username = State(initialValue: credential?.username ?? "")
        _method = State(initialValue: credential?.method ?? .password)
        _keyID = State(initialValue: credential?.sshKeyID)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Login") {
                    TextField("Label (optional)", text: $label)
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    Picker("Method", selection: $method) {
                        ForEach(CredentialAuthMethod.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                if method == .password {
                    Section("Password") {
                        HStack {
                            Group {
                                if revealPassword {
                                    TextField("Password", text: $password)
                                } else {
                                    SecureField("Password", text: $password)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.password)
                            Button {
                                revealPassword.toggle()
                            } label: {
                                Image(systemName: revealPassword ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } else {
                    Section {
                        SSHKeyPickerRows(selection: $keyID, noneLabel: "Choose a key…")
                    } header: {
                        Text("SSH Key")
                    } footer: {
                        Text("Keys live in the SSH key library and can be shared by several logins and connections.")
                    }
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Login" : "Edit Login")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave)
                }
            }
            .onAppear(perform: loadSecret)
        }
    }

    private var canSave: Bool {
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch method {
        case .password: return !password.isEmpty
        case .privateKey: return keys.key(id: keyID) != nil
        }
    }

    private func loadSecret() {
        guard !loaded, let existing else { return }
        loaded = true
        password = credentials.secret(for: existing.id)?.password ?? ""
    }

    private func save() {
        var credential = existing ?? Credential(label: "", username: "", method: method)
        credential.label = label.trimmingCharacters(in: .whitespaces)
        credential.username = username.trimmingCharacters(in: .whitespaces)
        credential.method = method

        let secret: CredentialSecret
        switch method {
        case .password:
            secret = CredentialSecret(password: password)
            credential.sshKeyID = nil
            credential.publicKeyLine = nil
        case .privateKey:
            guard let key = keys.key(id: keyID) else { error = "Choose an SSH key."; return }
            secret = CredentialSecret()
            credential.sshKeyID = key.id
            credential.publicKeyLine = key.publicKeyLine
            if credential.label.isEmpty { credential.label = "\(credential.username) (\(key.name))" }
        }

        do {
            try credentials.save(credential, secret: secret)
            onSave?(credential)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
