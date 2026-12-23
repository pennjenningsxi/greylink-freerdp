// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import UIKit

/// Starts RDP sessions by handing them to Microsoft's Windows App
/// (formerly "Remote Desktop") through the documented `rdp://` URI scheme,
/// or by exporting a standard `.rdp` file that any RDP client can open.
///
/// See README → "RDP" for how to swap in an embedded FreeRDP engine instead.
enum RDPLauncher {
    /// Microsoft Windows App on the App Store.
    static let windowsAppStoreURL = URL(string: "https://apps.apple.com/app/windows-app/id714464092")!

    static func username(for connection: Connection, credential: Credential?) -> String? {
        guard let user = credential?.username, !user.isEmpty else { return nil }
        let domain = connection.rdp.domain.trimmingCharacters(in: .whitespaces)
        if domain.isEmpty || user.contains("\\") || user.contains("@") { return user }
        return "\(domain)\\\(user)"
    }

    /// The RDP file settings shared by the URI and the exported .rdp file.
    static func settings(for connection: Connection, credential: Credential?) -> [(String, String)] {
        var s: [(String, String)] = [
            ("full address", "s:\(connection.host):\(connection.port)"),
            ("screen mode id", "i:\(connection.rdp.screenMode.rawValue)"),
            ("audiomode", "i:\(connection.rdp.playAudioOnDevice ? 0 : 2)"),
            ("redirectclipboard", "i:\(connection.rdp.redirectClipboard ? 1 : 0)")
        ]
        if let user = username(for: connection, credential: credential) {
            s.append(("username", "s:\(user)"))
        }
        let gateway = connection.rdp.gateway.trimmingCharacters(in: .whitespaces)
        if !gateway.isEmpty {
            s.append(("gatewayhostname", "s:\(gateway)"))
            s.append(("gatewayusagemethod", "i:1"))
        }
        return s
    }

    /// Builds the legacy `rdp://` link that Windows App on iOS/iPadOS understands.
    ///
    /// Microsoft documents it as `rdp://full%20address=s:mypc:3389&…`, but on iOS 17+
    /// `URL(string:)` follows RFC 3986 and rejects that string: everything after `rdp://`
    /// is parsed as a host, where raw `:` (and `\` in DOMAIN\user) are not allowed.
    /// So every key and value is percent-encoded down to RFC 3986 "unreserved"
    /// characters; only the `=` and `&` separators stay literal (both are legal there).
    static func launchURL(for connection: Connection, credential: Credential?) -> URL? {
        let unreserved = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let query = settings(for: connection, credential: credential).map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: unreserved) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return URL(string: "rdp://\(query)")
    }

    /// Writes a `.rdp` file to the temporary directory for sharing / "Open in…".
    static func exportRDPFile(for connection: Connection, credential: Credential?) throws -> URL {
        let body = settings(for: connection, credential: credential)
            .map { "\($0.0):\($0.1)" }
            .joined(separator: "\r\n") + "\r\n"
        let name = SessionLogger.sanitize(connection.name) + ".rdp"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Keeps the document controller alive while its menu is on screen.
    @MainActor private static var openInController: UIDocumentInteractionController?

    /// Offers the `.rdp` file to other apps ("Open in Windows App").
    /// Returns false if no installed app can open it.
    @MainActor
    @discardableResult
    static func presentOpenIn(fileURL: URL) -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              var top = scene.keyWindow?.rootViewController else { return false }
        while let presented = top.presentedViewController { top = presented }
        let controller = UIDocumentInteractionController(url: fileURL)
        controller.name = fileURL.lastPathComponent
        openInController = controller
        let anchor = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
        return controller.presentOpenInMenu(from: anchor, in: top.view, animated: true)
    }

    @MainActor
    static func canLaunch() -> Bool {
        guard let probe = URL(string: "rdp://") else { return false }
        return UIApplication.shared.canOpenURL(probe)
    }

    @MainActor
    static func launch(_ url: URL) async -> Bool {
        await UIApplication.shared.open(url)
    }

    /// Copies the password to the clipboard for 90 seconds, on this device only,
    /// so it can be pasted into the RDP client's login prompt.
    @MainActor
    static func copyPasswordTemporarily(_ password: String) {
        UIPasteboard.general.setItems(
            [[UIPasteboard.typeAutomatic: password]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(90)])
    }
}
