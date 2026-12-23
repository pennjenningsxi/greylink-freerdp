// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// RDP session screen: GreyLink's built-in client, or the Windows App hand-off.
struct RDPSessionView: View {
    @ObservedObject var model: RDPSessionModel
    var onClose: () -> Void

    var body: some View {
        if model.usesBuiltInClient {
            BuiltInRDPView(model: model, onClose: onClose)
        } else {
            RDPExternalLaunchView(model: model, onClose: onClose)
        }
    }
}

/// The remote desktop, drawn by GreyLink's FreeRDP engine.
private struct BuiltInRDPView: View {
    @ObservedObject var model: RDPSessionModel
    var onClose: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var showControls = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                RDPCanvasHost(canvas: model.canvas)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .opacity(model.status == .connected ? 1 : 0.35)
                overlay
                    .padding()
            }
            .onAppear {
                model.setViewSize(geo.size, scale: displayScale)
                if model.status == .idle { model.start() }
            }
        }
        .navigationTitle(model.connection.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if model.isLogging { RecordingBadge() }
                StatusPill(status: model.status)
                Button { model.canvas.toggleKeyboard() } label: {
                    Label("Keyboard", systemImage: "keyboard")
                }
                .disabled(model.status != .connected)
                Menu {
                    Button { model.sendCtrlAltDel() } label: { Label("Send Ctrl+Alt+Del", systemImage: "command") }
                        .disabled(model.status != .connected)
                    Button { model.canvas.resetZoom() } label: { Label("Reset Zoom", systemImage: "arrow.down.right.and.arrow.up.left") }
                    Button { showControls = true } label: { Label("Pointer Controls", systemImage: "cursorarrow.click") }
                    Section {
                        if model.status.isLive {
                            Button(role: .destructive) { model.disconnect() } label: {
                                Label("Disconnect", systemImage: "bolt.slash")
                            }
                        } else {
                            Button { model.reconnect() } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                        }
                        Button(role: .destructive, action: onClose) { Label("Close Session", systemImage: "xmark.circle") }
                    }
                } label: {
                    Label("Session", systemImage: "ellipsis.circle")
                }
            }
        }
        .alert("Pointer Controls", isPresented: $showControls) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("""
            Move: slide a finger anywhere (like a trackpad), touch with Apple Pencil, or use a mouse or trackpad.

            Tap: click at the pointer.
            Tap twice: double-click.
            Tap, then touch and hold still: long press. Keep holding and slide to drag; lift to let go.

            Two-finger tap: right-click.
            Two-finger slide: scroll (moves the view when zoomed in).
            Pinch: zoom.
            """)
        }
        .alert(model.certificatePrompt?.changed == true ? "Warning: Certificate Changed" : "Trust This Computer?",
               isPresented: Binding(get: { model.certificatePrompt != nil },
                                    set: { shown in if !shown, model.certificatePrompt != nil { model.answerCertificate(.reject) } }),
               presenting: model.certificatePrompt) { _ in
            Button("Always Trust") { model.answerCertificate(.acceptAlways) }
            Button("Trust Once") { model.answerCertificate(.acceptOnce) }
            Button("Cancel", role: .cancel) { model.answerCertificate(.reject) }
        } message: { info in
            Text((info.changed
                  ? "The certificate for \(info.host) is different from the one trusted before. This could mean someone is intercepting the connection.\n\n"
                  : "GreyLink can't verify the identity of \(info.host). Many RDP servers use a self-signed certificate.\n\n")
                 + "Name: \(info.commonName)\nIssuer: \(info.issuer)\nFingerprint: \(info.fingerprint)")
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.status {
        case .needsCredentials:
            LoginPromptView(connection: model.connection, kind: model.loginPromptKind, allowSave: true) { user, pass, save in
                model.provideCredentials(username: user, password: pass, save: save)
            } onCancel: { onClose() }
        case .idle, .connecting:
            Panel {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Connecting to \(model.connection.addressDescription)…").font(.headline)
                    Button("Cancel", role: .cancel) { model.disconnect(); onClose() }
                }
            }
        case .failed(let message):
            Panel {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.red)
                    Text("Couldn't connect").font(.headline)
                    Text(message).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                    HStack {
                        Button("Close", role: .cancel, action: onClose).buttonStyle(.bordered)
                        Button("Try Again") { model.reconnect() }
                            .buttonStyle(.borderedProminent).foregroundStyle(.black)
                    }
                }
            }
        case .disconnected(let reason):
            Panel {
                VStack(spacing: 14) {
                    Image(systemName: "bolt.slash").font(.largeTitle).foregroundStyle(Theme.secondaryText)
                    Text(reason ?? "Disconnected").font(.headline).multilineTextAlignment(.center)
                    HStack {
                        Button("Close", action: onClose).buttonStyle(.bordered)
                        Button("Reconnect") { model.reconnect() }
                            .buttonStyle(.borderedProminent).foregroundStyle(.black)
                    }
                }
            }
        case .connected:
            EmptyView()
        }
    }
}

/// Hosts the session's long-lived canvas view inside SwiftUI.
private struct RDPCanvasHost: UIViewRepresentable {
    let canvas: RDPCanvasView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if canvas.superview !== container { attach(to: container) }
    }

    private func attach(to container: UIView) {
        canvas.removeFromSuperview()
        canvas.frame = container.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(canvas)
    }
}


/// Hands the session to Microsoft Windows App (fallback when the built-in client is
/// unavailable or "Open RDP in Windows App" is switched on in Settings).
struct RDPExternalLaunchView: View {
    @ObservedObject var model: RDPSessionModel
    var onClose: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var exportURL: URL?
    @AppStorage("rdp.launchMethod") private var launchMethod: String = RDPLaunchMethod.link.rawValue

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    ProtocolIcon(kind: .rdp, size: 72)
                    Text(model.connection.name).font(.title2.weight(.semibold))
                    Text(model.connection.addressDescription).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    HStack(spacing: 8) {
                        StatusPill(status: model.status)
                        if model.isLogging { RecordingBadge() }
                    }
                }
                .padding(.top, 24)

                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        row("User", RDPLauncher.username(for: model.connection, credential: model.credential) ?? "Asked by the RDP client")
                        if !model.connection.rdp.gateway.isEmpty { row("Gateway", model.connection.rdp.gateway) }
                        row("Display", model.connection.rdp.screenMode.displayName)
                        row("Clipboard", model.connection.rdp.redirectClipboard ? "Shared" : "Off")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(spacing: 12) {
                    Picker("Launch with", selection: $launchMethod) {
                        ForEach(RDPLaunchMethod.allCases) { Text($0.displayName).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)

                    Button {
                        Task { await model.launch(method: RDPLaunchMethod(rawValue: launchMethod) ?? .link) }
                    } label: {
                        Label("Launch Remote Desktop", systemImage: "display")
                            .font(.headline)
                            .frame(maxWidth: 360)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)

                    if model.savedPassword != nil {
                        Button { model.copyPassword() } label: {
                            Label("Copy Password (90 s)", systemImage: "key.horizontal")
                                .frame(maxWidth: 360)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button { model.openRDPFile() } label: {
                        Label("Open .rdp File in…", systemImage: "doc.badge.arrow.up")
                            .frame(maxWidth: 360)
                    }
                    .buttonStyle(.bordered)

                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Label("Export .rdp File", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: 360)
                        }
                        .buttonStyle(.bordered)
                    }

                    if !model.clientInstalled {
                        Button { openURL(RDPLauncher.windowsAppStoreURL) } label: {
                            Label("Get Microsoft Windows App", systemImage: "arrow.down.app")
                                .frame(maxWidth: 360)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let message = model.message {
                    Text(message).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                if case .failed(let error) = model.status {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                Text(RDPEngine.isAvailable
                     ? "“Open RDP in Windows App” is on in Settings, so this session is handed to Microsoft Windows App. Turn it off to use GreyLink's built-in RDP client."
                     : "GreyLink's built-in RDP engine wasn't linked into this build (Xcode couldn't fetch the greylink-freerdp package), so the session is handed to Microsoft Windows App.")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationTitle(model.connection.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive, action: onClose) { Label("Close Session", systemImage: "xmark.circle") }
            }
        }
        .onAppear {
            if exportURL == nil { exportURL = model.exportFile() }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.secondaryText)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
