// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct SessionContainerView: View {
    @EnvironmentObject private var sessions: SessionManager
    let session: ActiveSession
    @Binding var selection: SidebarItem?

    var body: some View {
        switch session {
        case .terminal(let model):
            TerminalSessionView(model: model, onClose: close)
        case .scp(let model):
            SCPSessionView(model: model, onClose: close)
        case .rdp(let model):
            RDPSessionView(model: model, onClose: close)
        }
    }

    /// Closing from the session's own Close button shows the next tab, like closing a browser tab.
    private func close() {
        let all = sessions.sessions
        var next: SidebarItem = .connection(session.connection.id)
        if let i = all.firstIndex(where: { $0.id == session.id }) {
            if all.indices.contains(i + 1) { next = .session(all[i + 1].id) }
            else if i > 0 { next = .session(all[i - 1].id) }
        }
        sessions.close(id: session.id)
        selection = next
    }
}

// MARK: - Shared overlays for SSH-based sessions

/// Login prompt / progress / error states shown over a session until it is connected.
struct SSHStatusOverlay: View {
    @ObservedObject var model: SSHSessionModel
    var onClose: () -> Void

    var body: some View {
        switch model.status {
        case .needsCredentials:
            LoginPromptView(connection: model.connection,
                            kind: model.loginPromptKind,
                            allowSave: model.allowsSavingLogin) { user, pass, save in
                model.provideCredentials(username: user, password: pass, save: save)
            } onCancel: { onClose() }
        case .connecting, .idle:
            Panel {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Connecting to \(model.connection.addressDescription)…")
                        .font(.headline)
                    Button("Cancel", role: .cancel) { onClose() }
                }
            }
        case .failed(let message):
            Panel {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.red)
                    Text("Couldn't connect").font(.headline)
                    Text(message).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    HStack {
                        Button("Close", role: .cancel) { onClose() }
                            .buttonStyle(.bordered)
                        Button("Try Again") { model.status = .idle; model.start() }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(.black)
                    }
                }
            }
        case .connected, .disconnected:
            EmptyView()
        }
    }
}

struct LoginPromptView: View {
    let connection: Connection
    var kind: LoginPromptKind = .password(prefill: nil)
    var allowSave: Bool = true
    var onSubmit: (String, String, Bool) -> Void
    var onCancel: () -> Void

    @State private var username = ""
    @State private var password = ""
    @State private var save = true
    @FocusState private var focus: Field?
    private enum Field { case user, pass }

    private var keyName: String? {
        if case .keyUsername(let name) = kind { return name }
        return nil
    }

    private var canSubmit: Bool {
        !username.isEmpty && (keyName != nil || !password.isEmpty)
    }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ProtocolIcon(kind: connection.kind)
                    VStack(alignment: .leading) {
                        Text("Log in to \(connection.name)").font(.headline)
                        Text(connection.addressDescription).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .user)
                    .submitLabel(keyName == nil ? .next : .go)
                    .onSubmit { if keyName == nil { focus = .pass } else { submit() } }
                    .padding(10)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))
                if let keyName {
                    Label("Signing in with SSH key “\(keyName)”", systemImage: "key.viewfinder")
                        .font(.subheadline)
                        .foregroundStyle(Theme.accent)
                } else {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .pass)
                        .submitLabel(.go)
                        .onSubmit(submit)
                        .padding(10)
                        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))
                }
                if allowSave {
                    Toggle("Save this login", isOn: $save)
                }
                if keyName == nil && allowSave {
                    Text("Prefer an SSH key? Pick one for this connection in Edit › SSH Key.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                HStack {
                    Button("Cancel", role: .cancel, action: onCancel).buttonStyle(.bordered)
                    Spacer()
                    Button("Connect", action: submit)
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.black)
                        .disabled(!canSubmit)
                }
            }
        }
        .padding()
        .onAppear {
            if case .password(let prefill) = kind, let prefill, username.isEmpty {
                username = prefill
                focus = .pass
            } else {
                focus = .user
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        onSubmit(username, password, save && allowSave)
    }
}

// MARK: - Host key prompt

private struct HostKeyAlertModifier: ViewModifier {
    @ObservedObject var model: SSHSessionModel

    func body(content: Content) -> some View {
        content.alert(
            model.hostKeyPrompt?.isMismatch == true ? "Warning: Host Key Changed"
                : (model.hostKeyPrompt?.securityNoteIsSevere == true ? "Weak Server Security" : "Trust This Host?"),
            isPresented: Binding(
                get: { model.hostKeyPrompt != nil },
                set: { shown in if !shown, model.hostKeyPrompt != nil { model.answerHostKeyPrompt(trust: false) } }),
            presenting: model.hostKeyPrompt
        ) { prompt in
            Button(prompt.isMismatch ? "Trust New Key" : (prompt.securityNoteIsSevere ? "Connect Anyway" : "Trust and Connect"),
                   role: prompt.isMismatch || prompt.securityNoteIsSevere ? .destructive : nil) {
                model.answerHostKeyPrompt(trust: true)
            }
            Button("Cancel", role: .cancel) { model.answerHostKeyPrompt(trust: false) }
        } message: { prompt in
            if let previous = prompt.previousFingerprint {
                Text("The key for \(prompt.endpoint) is different from the one saved earlier. This could mean someone is intercepting the connection.\n\nSaved: \(previous)\nNew: \(prompt.keyType) \(prompt.fingerprint)\(Self.noteText(prompt))")
            } else {
                Text("First connection to \(prompt.endpoint).\n\n\(prompt.keyType)\n\(prompt.fingerprint)\n\nCheck that this fingerprint matches the server before trusting it.\(Self.noteText(prompt))")
            }
        }
    }
}

extension HostKeyAlertModifier {
    static func noteText(_ prompt: HostKeyPrompt) -> String {
        guard let note = prompt.securityNote else { return "" }
        return "\n\n\(prompt.securityNoteIsSevere ? "⚠️ " : "")\(note)"
    }
}

/// Dismissible banner listing weak-crypto findings for the current SSH connection.
struct SecurityWarningBanner: View {
    @ObservedObject var model: SSHSessionModel

    var body: some View {
        if !model.securityWarnings.isEmpty && !model.securityWarningsDismissed && model.status == .connected {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Weak security on this connection").font(.subheadline.weight(.semibold))
                    ForEach(model.securityWarnings, id: \.self) { w in
                        Text(w).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation { model.securityWarningsDismissed = true }
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss warning")
            }
            .padding(12)
            .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.5)))
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

extension View {
    func hostKeyPrompt(for model: SSHSessionModel) -> some View {
        modifier(HostKeyAlertModifier(model: model))
    }
}
