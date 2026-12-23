// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import UIKit

enum RDPLaunchMethod: String, CaseIterable, Identifiable {
    case link
    case file
    var id: String { rawValue }
    var displayName: String { self == .link ? "rdp:// link" : ".rdp file" }
}

/// An RDP session.
///
/// GreyLink runs RDP itself with its built-in FreeRDP engine. Handing the session to
/// Microsoft Windows App is kept as a fallback for builds without FreeRDP, or when
/// "Open RDP in Windows App" is switched on in Settings.
@MainActor
final class RDPSessionModel: ObservableObject, Identifiable {
    static let useExternalKey = "rdp.useExternalApp"

    let id = UUID()
    let startedAt = Date()
    @Published var connection: Connection
    @Published var status: SessionStatus = .idle
    @Published var message: String?
    @Published private(set) var isLogging = false

    // Built-in client state
    @Published var loginPromptKind: LoginPromptKind = .password(prefill: nil)
    @Published var certificatePrompt: RDPCertificateInfo?
    @Published private(set) var desktopSize: CGSize = .zero
    let usesBuiltInClient: Bool
    let canvas = RDPCanvasView(frame: .zero)

    let credentials: CredentialStore
    let connections: ConnectionStore
    private var logger: SessionLogger?
    private var engine: RDPEngine?
    private var viewSizeInPixels: CGSize = .zero
    private var certificateWait: (semaphore: DispatchSemaphore, box: DecisionBox)?
    private var username: String?

    private final class DecisionBox: @unchecked Sendable {
        var decision: RDPCertificateDecision = .reject
    }

    init(connection: Connection, credentials: CredentialStore, connections: ConnectionStore) {
        self.connection = connection
        self.credentials = credentials
        self.connections = connections
        usesBuiltInClient = RDPEngine.isAvailable && !UserDefaults.standard.bool(forKey: Self.useExternalKey)
        canvas.onTypedText = { [weak self] text in self?.logger?.logInput(Array(text.utf8)) }
        canvas.onInputToken = { [weak self] token in self?.logger?.logInputToken(token) }
    }

    var credential: Credential? { credentials.credential(id: connection.credentialID) }

    var savedPassword: String? {
        guard let credential, credential.method == .password else { return nil }
        return credentials.secret(for: credential.id)?.password
    }

    var clientInstalled: Bool { RDPLauncher.canLaunch() }

    // MARK: - Built-in client

    /// Called by the view with its size so "Fit to screen" can match the display.
    func setViewSize(_ points: CGSize, scale: CGFloat) {
        viewSizeInPixels = CGSize(width: points.width * min(scale, 2), height: points.height * min(scale, 2))
    }

    /// Starts the built-in session with the saved login, or asks for one.
    func start() {
        guard usesBuiltInClient, !status.isLive else { return }
        if let credential, credential.method == .password,
           let password = credentials.secret(for: credential.id)?.password {
            connect(username: credential.username, password: password)
        } else {
            loginPromptKind = .password(prefill: credential?.username)
            status = .needsCredentials
        }
    }

    func provideCredentials(username: String, password: String, save: Bool) {
        if save {
            let credential = Credential(label: "\(username)@\(connection.host)", username: username, method: .password)
            do {
                try credentials.save(credential, secret: CredentialSecret(password: password))
                connection.credentialID = credential.id
                connections.upsert(connection)
            } catch {
                status = .failed(error.localizedDescription)
                return
            }
        }
        connect(username: username, password: password)
    }

    private func requestedSize() -> (Int, Int) {
        if let fixed = connection.rdp.resolution.fixedSize { return fixed }
        var w = Int(viewSizeInPixels.width), h = Int(viewSizeInPixels.height)
        if w < 640 || h < 480 { (w, h) = (1280, 720) }
        // Keep within what servers accept; width must be a multiple of 4.
        let scale = min(1, 3840 / Double(max(w, 1)), 2160 / Double(max(h, 1)))
        w = Int(Double(w) * scale) & ~3
        h = Int(Double(h) * scale) & ~1
        return (max(w, 640), max(h, 480))
    }

    private func connect(username: String, password: String) {
        let engine = RDPEngine()
        self.engine = engine
        self.username = username
        canvas.engine = engine
        status = .connecting

        let domain = connection.rdp.domain.trimmingCharacters(in: .whitespaces)
        if logger == nil {
            logger = SessionLogger.startIfEnabled(for: connection, username: domain.isEmpty ? username : "\(domain)\\\(username)")
            isLogging = logger != nil
        }
        let (w, h) = requestedSize()
        logger?.logEvent("Connecting to \(connection.host):\(connection.port) as \(domain.isEmpty ? username : "\(domain)\\\(username)") (built-in RDP client, FreeRDP \(RDPEngine.version), \(w)x\(h))")

        engine.onState = { @Sendable [weak self, weak engine] state, text in
            DispatchQueue.main.async {
                guard let engine else { return }
                self?.engineStateChanged(state, text, engine: engine)
            }
        }
        engine.onResize = { @Sendable [weak self] width, height in
            DispatchQueue.main.async {
                self?.desktopSize = CGSize(width: width, height: height)
                self?.logger?.logEvent("Remote desktop size \(width)x\(height)")
            }
        }
        engine.onCertificate = { @Sendable [weak self] info in
            // Runs on FreeRDP's worker thread: ask on the main thread and wait.
            let semaphore = DispatchSemaphore(value: 0)
            let box = DecisionBox()
            DispatchQueue.main.async {
                guard let self else { semaphore.signal(); return }
                self.certificateWait = (semaphore, box)
                self.certificatePrompt = info
            }
            semaphore.wait()
            return box.decision
        }

        let config = RDPEngineConfig(host: connection.host, port: connection.port, username: username,
                                     password: password, domain: domain.isEmpty ? nil : domain,
                                     gateway: connection.rdp.gateway.isEmpty ? nil : connection.rdp.gateway,
                                     width: w, height: h, adminSession: connection.rdp.adminSession)
        if !engine.start(config) {
            status = .failed("Couldn't start the RDP client.")
            logger?.logEvent("RDP engine failed to start")
        }
    }

    private func engineStateChanged(_ state: RDPEngineState, _ text: String, engine: RDPEngine) {
        guard engine === self.engine else { return }   // ignore a previous session
        switch state {
        case .connecting:
            status = .connecting
        case .connected:
            status = .connected
            connections.markConnected(id: connection.id)
            logger?.logEvent("Connected")
        case .failed:
            status = .failed(Self.friendly(text))
            logger?.logEvent(text)
            releaseEngine()
        case .disconnected:
            if status.isLive || status == .idle { status = .disconnected(Self.friendly(text)) }
            logger?.logEvent(text.isEmpty ? "Disconnected" : text)
            releaseEngine()
        }
    }

    /// Turns FreeRDP's error names into plain language.
    private static func friendly(_ text: String) -> String {
        let map: [(String, String)] = [
            ("LOGON_FAILURE", "Wrong username or password."),
            ("AUTHENTICATION_FAILED", "Authentication failed. Check the username, password and domain."),
            ("PASSWORD_EXPIRED", "The password has expired. Change it on the server, then try again."),
            ("ACCOUNT_LOCKED", "The account is locked out."),
            ("ACCOUNT_DISABLED", "The account is disabled."),
            ("DNS_NAME_NOT_FOUND", "The host name couldn't be found."),
            ("CONNECT_FAILED", "Couldn't reach the host. Check the address, port and network."),
            ("CONNECT_CANCELLED", "The connection was cancelled."),
            ("TLS_CONNECT_FAILED", "The secure (TLS) connection failed."),
            ("SECURITY_NEGO_CONNECT_FAILED", "The server rejected the security settings (NLA/TLS)."),
            ("CONNECT_TRANSPORT_FAILED", "The connection was dropped."),
            ("INSUFFICIENT_PRIVILEGES", "This account isn't allowed to sign in remotely."),
            ("SERVER_DENIED_CONNECTION", "The server refused the connection."),
            ("LOGOFF_BY_USER", "You signed out of the remote session.")
        ]
        for (key, friendly) in map where text.contains(key) { return friendly }
        return text.isEmpty ? "Disconnected" : text
    }

    func answerCertificate(_ decision: RDPCertificateDecision) {
        guard let wait = certificateWait, let info = certificatePrompt else { return }
        certificatePrompt = nil
        certificateWait = nil
        wait.box.decision = decision
        logger?.logEvent(decision == .reject
                         ? "Server certificate rejected (\(info.fingerprint))"
                         : "Server certificate accepted\(decision == .acceptAlways ? " and remembered" : " once") (CN=\(info.commonName), \(info.fingerprint))")
        if decision == .reject { status = .failed("The server's certificate was not trusted.") }
        wait.semaphore.signal()
    }

    func disconnect() {
        if certificatePrompt != nil { answerCertificate(.reject) }
        if status.isLive { status = .disconnected(nil) }
        logger?.logEvent("Disconnected by user")
        releaseEngine()
    }

    func reconnect() {
        disconnect()
        status = .idle
        start()
    }

    func sendCtrlAltDel() { canvas.sendCtrlAltDel() }

    /// Stops the engine off the main thread (joining FreeRDP's thread can take a moment).
    private func releaseEngine() {
        guard let engine else { return }
        self.engine = nil
        canvas.engine = nil
        DispatchQueue.global(qos: .userInitiated).async { engine.stop() }
    }

    // MARK: - Windows App fallback

    /// Starts the session: by rdp:// link, or by handing Windows App a .rdp file.
    /// Falls back to the .rdp file automatically if the link can't be used.
    func launch(method: RDPLaunchMethod = .link) async {
        if logger == nil {
            logger = SessionLogger.startIfEnabled(for: connection, username: RDPLauncher.username(for: connection, credential: credential))
            isLogging = logger != nil
        }
        logger?.logEvent("Launching Windows App: \(connection.host):\(connection.port) (\(method.displayName))")
        guard clientInstalled else {
            status = .failed("Microsoft Windows App isn't installed. Install it from the App Store, then try again.")
            logger?.logEvent("Launch stopped: Windows App is not installed")
            return
        }
        status = .connecting
        if method == .link, let url = RDPLauncher.launchURL(for: connection, credential: credential) {
            if await RDPLauncher.launch(url) {
                status = .connected
                message = "Opened in Windows App. If it reports “Incorrect URL”, switch Launch with to .rdp file."
                connections.markConnected(id: connection.id)
                logger?.logEvent("Session handed to Windows App via rdp:// link; screen and keyboard I/O are not captured here.")
                return
            }
            logger?.logEvent("rdp:// link was not accepted; falling back to .rdp file")
        }
        openRDPFile()
    }

    func openRDPFile() {
        guard let url = exportFile() else {
            status = .failed("Couldn't create the .rdp file.")
            return
        }
        if RDPLauncher.presentOpenIn(fileURL: url) {
            status = .connected
            message = "Choose Windows App to open \(url.lastPathComponent)."
            connections.markConnected(id: connection.id)
            logger?.logEvent("Offered \(url.lastPathComponent) to Windows App (Open in…)")
        } else {
            status = .failed("No installed app can open .rdp files.")
        }
    }

    func copyPassword() {
        guard let password = savedPassword else { return }
        RDPLauncher.copyPasswordTemporarily(password)
        message = "Password copied for 90 seconds."
        logger?.logEvent("Password copied to clipboard (value not logged)")
    }

    func exportFile() -> URL? {
        try? RDPLauncher.exportRDPFile(for: connection, credential: credential)
    }

    // MARK: - Closing

    func end() {
        if usesBuiltInClient { disconnect() }
        logger?.close(reason: "RDP session closed in GreyLink")
        logger = nil
        isLogging = false
        status = .disconnected(nil)
    }
}
