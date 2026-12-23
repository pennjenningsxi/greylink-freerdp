// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import CoreGraphics

/// Server certificate details shown to the user before trusting an RDP host.
struct RDPCertificateInfo: Identifiable {
    let id = UUID()
    let host: String
    let port: Int
    let commonName: String
    let subject: String
    let issuer: String
    let fingerprint: String
    let changed: Bool
}

enum RDPCertificateDecision: Int32 {
    case reject = 0        // GL_RDP_CERT_REJECT
    case acceptAlways = 1  // GL_RDP_CERT_ACCEPT_ALWAYS
    case acceptOnce = 2    // GL_RDP_CERT_ACCEPT_ONCE
}

enum RDPEngineState {
    case connecting, connected, disconnected, failed
}

struct RDPEngineConfig {
    var host: String
    var port: Int
    var username: String?
    var password: String?
    var domain: String?
    var gateway: String?
    var width: Int
    var height: Int
    var adminSession: Bool
}

/// Swift wrapper around the embedded FreeRDP client (GLRDPBridge.c).
/// Callbacks arrive on FreeRDP's worker thread.
final class RDPEngine: @unchecked Sendable {
    /// True when FreeRDP.xcframework is linked into this build.
    static var isAvailable: Bool { gl_rdp_available() }
    static var version: String { String(cString: gl_rdp_version()) }

    let framebuffer = RDPFramebuffer()

    var onState: (@Sendable (RDPEngineState, String) -> Void)?
    var onResize: (@Sendable (Int, Int) -> Void)?
    /// Called on the worker thread; may block until the user decides.
    var onCertificate: (@Sendable (RDPCertificateInfo) -> RDPCertificateDecision)?

    private var session: OpaquePointer?
    private let lock = NSLock()

    deinit {
        if let session { gl_rdp_free(session) }
    }

    @discardableResult
    func start(_ config: RDPEngineConfig) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard session == nil else { return false }

        var callbacks = GLRDPCallbacks()
        callbacks.user = Unmanaged.passUnretained(self).toOpaque()
        callbacks.on_frame = { user, buffer, stride, width, height, x, y, w, h in
            guard let user, let buffer else { return }
            let engine = Unmanaged<RDPEngine>.fromOpaque(user).takeUnretainedValue()
            engine.framebuffer.update(from: buffer, stride: Int(stride), width: Int(width), height: Int(height),
                                      dirtyX: Int(x), dirtyY: Int(y), dirtyW: Int(w), dirtyH: Int(h))
        }
        callbacks.on_resize = { user, width, height in
            guard let user else { return }
            let engine = Unmanaged<RDPEngine>.fromOpaque(user).takeUnretainedValue()
            engine.framebuffer.resize(width: Int(width), height: Int(height))
            engine.onResize?(Int(width), Int(height))
        }
        callbacks.on_verify_certificate = { user, host, port, commonName, subject, issuer, fingerprint, changed in
            guard let user else { return Int32(RDPCertificateDecision.reject.rawValue) }
            let engine = Unmanaged<RDPEngine>.fromOpaque(user).takeUnretainedValue()
            func str(_ p: UnsafePointer<CChar>?) -> String { p.map { String(cString: $0) } ?? "" }
            let info = RDPCertificateInfo(host: str(host), port: Int(port), commonName: str(commonName),
                                          subject: str(subject), issuer: str(issuer),
                                          fingerprint: str(fingerprint), changed: changed)
            return (engine.onCertificate?(info) ?? .reject).rawValue
        }
        callbacks.on_state = { user, state, message in
            guard let user else { return }
            let engine = Unmanaged<RDPEngine>.fromOpaque(user).takeUnretainedValue()
            let text = message.map { String(cString: $0) } ?? ""
            let mapped: RDPEngineState
            // Anonymous C enum constants import into Swift as Int.
            switch Int(state) {
            case GL_RDP_STATE_CONNECTING: mapped = .connecting
            case GL_RDP_STATE_CONNECTED: mapped = .connected
            case GL_RDP_STATE_FAILED: mapped = .failed
            default: mapped = .disconnected
            }
            engine.onState?(mapped, text)
        }

        // C strings only need to live for the duration of gl_rdp_create (FreeRDP copies them).
        let created: OpaquePointer? = withCStrings([config.host, config.username, config.password,
                                                    config.domain, config.gateway]) { p in
            var c = GLRDPConfig()
            c.host = p[0]
            c.port = UInt16(clamping: config.port)
            c.username = p[1]
            c.password = p[2]
            c.domain = p[3]
            c.gateway = p[4]
            c.width = UInt32(clamping: config.width)
            c.height = UInt32(clamping: config.height)
            c.admin_session = config.adminSession
            return gl_rdp_create(&c, callbacks)
        }
        guard let created else { return false }
        session = created
        return gl_rdp_start(created)
    }

    /// Disconnects and waits for the worker thread. Call off the main thread.
    func stop() {
        lock.lock()
        let s = session
        session = nil
        lock.unlock()
        if let s {
            gl_rdp_stop(s)
            gl_rdp_free(s)
        }
    }

    // MARK: Input

    private var current: OpaquePointer? {
        lock.lock(); defer { lock.unlock() }
        return session
    }

    /// `flags` is a combination of GL_PTR_* values.
    func mouse(_ flags: Int, x: Int, y: Int) {
        guard let s = current else { return }
        gl_rdp_send_mouse(s, UInt16(truncatingIfNeeded: flags), UInt16(clamping: max(0, x)), UInt16(clamping: max(0, y)))
    }

    func wheel(_ delta: Int, horizontal: Bool, x: Int, y: Int) {
        guard let s = current, delta != 0 else { return }
        gl_rdp_send_wheel(s, Int16(clamping: delta), horizontal, UInt16(clamping: max(0, x)), UInt16(clamping: max(0, y)))
    }

    func text(_ string: String) {
        guard let s = current else { return }
        for unit in string.utf16 { gl_rdp_send_unicode(s, unit) }
    }

    func key(_ scancode: UInt32, down: Bool) {
        guard let s = current else { return }
        gl_rdp_send_scancode(s, scancode, down)
    }

    func tap(_ scancode: UInt32, modifiers: [UInt32] = []) {
        modifiers.forEach { key($0, down: true) }
        key(scancode, down: true)
        key(scancode, down: false)
        modifiers.reversed().forEach { key($0, down: false) }
    }
}

/// Calls `body` with C string pointers for each (optional) string.
private func withCStrings<R>(_ strings: [String?], _ body: ([UnsafePointer<CChar>?]) -> R) -> R {
    let copies: [UnsafeMutablePointer<CChar>?] = strings.map { s in s.flatMap { strdup($0) } }
    defer { copies.forEach { free($0) } }
    return body(copies.map { $0.map { UnsafePointer($0) } })
}

/// Thread-safe copy of the remote desktop's pixels (BGRX, 32 bits per pixel).
final class RDPFramebuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data: UnsafeMutableRawPointer?
    private(set) var width = 0
    private(set) var height = 0
    private var bytesPerRow = 0
    private var dirty = false

    deinit { data?.deallocate() }

    func resize(width: Int, height: Int) {
        lock.lock(); defer { lock.unlock() }
        guard width > 0, height > 0, width != self.width || height != self.height else { return }
        data?.deallocate()
        bytesPerRow = width * 4
        data = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * height, alignment: 16)
        data?.initializeMemory(as: UInt8.self, repeating: 0, count: bytesPerRow * height)
        self.width = width
        self.height = height
        dirty = true
    }

    func update(from src: UnsafePointer<UInt8>, stride: Int, width: Int, height: Int,
                dirtyX: Int, dirtyY: Int, dirtyW: Int, dirtyH: Int) {
        if width != self.width || height != self.height { resize(width: width, height: height) }
        lock.lock(); defer { lock.unlock() }
        guard let data else { return }
        let x0 = max(0, dirtyX), y0 = max(0, dirtyY)
        let x1 = min(width, dirtyX + dirtyW), y1 = min(height, dirtyY + dirtyH)
        guard x1 > x0, y1 > y0 else { return }
        let rowBytes = (x1 - x0) * 4
        for row in y0..<y1 {
            memcpy(data + row * bytesPerRow + x0 * 4, src + row * stride + x0 * 4, rowBytes)
        }
        dirty = true
    }

    /// Returns a snapshot image if the pixels changed since the last call.
    func takeImageIfDirty() -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        guard dirty, let data, width > 0, height > 0 else { return nil }
        dirty = false
        let bytes = Data(bytes: data, count: bytesPerRow * height)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    func markDirty() {
        lock.lock(); dirty = true; lock.unlock()
    }
}

/// PC/AT set-1 scancodes as FreeRDP expects them (0x100 = extended / E0 prefix).
enum RDPScancode {
    static let escape: UInt32 = 0x01, backspace: UInt32 = 0x0E, tab: UInt32 = 0x0F, enter: UInt32 = 0x1C
    static let leftCtrl: UInt32 = 0x1D, leftShift: UInt32 = 0x2A, leftAlt: UInt32 = 0x38, space: UInt32 = 0x39
    static let leftWin: UInt32 = 0x15B, delete: UInt32 = 0x153, insert: UInt32 = 0x152
    static let home: UInt32 = 0x147, end: UInt32 = 0x14F, pageUp: UInt32 = 0x149, pageDown: UInt32 = 0x151
    static let up: UInt32 = 0x148, down: UInt32 = 0x150, left: UInt32 = 0x14B, right: UInt32 = 0x14D
    static let f1: UInt32 = 0x3B

    static func function(_ n: Int) -> UInt32 {
        switch n {
        case 1...10: return f1 + UInt32(n - 1)
        case 11: return 0x57
        case 12: return 0x58
        default: return f1
        }
    }

    /// USB HID keyboard usage (UIKeyboardHIDUsage raw value) → scancode.
    static func fromHID(_ usage: Int) -> UInt32? { hid[usage] }

    /// Scancode for a lowercase letter or digit, used with sticky Ctrl/Alt/Win.
    static func fromCharacter(_ c: Character) -> UInt32? {
        guard let ascii = c.lowercased().unicodeScalars.first?.value else { return nil }
        switch ascii {
        case 0x61...0x7A: return hid[Int(ascii - 0x61) + 0x04]   // a–z
        case 0x31...0x39: return hid[Int(ascii - 0x31) + 0x1E]   // 1–9
        case 0x30: return hid[0x27]                               // 0
        default: return nil
        }
    }

    private static let hid: [Int: UInt32] = {
        var m: [Int: UInt32] = [:]
        let letters: [UInt32] = [0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
                                 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C]
        for (i, sc) in letters.enumerated() { m[0x04 + i] = sc }                // A–Z
        for i in 0..<9 { m[0x1E + i] = UInt32(0x02 + i) }                       // 1–9
        m[0x27] = 0x0B                                                          // 0
        let rest: [Int: UInt32] = [
            0x28: 0x1C, 0x29: 0x01, 0x2A: 0x0E, 0x2B: 0x0F, 0x2C: 0x39,         // enter esc bksp tab space
            0x2D: 0x0C, 0x2E: 0x0D, 0x2F: 0x1A, 0x30: 0x1B, 0x31: 0x2B, 0x32: 0x2B,
            0x33: 0x27, 0x34: 0x28, 0x35: 0x29, 0x36: 0x33, 0x37: 0x34, 0x38: 0x35,
            0x39: 0x3A,                                                          // caps lock
            0x3A: 0x3B, 0x3B: 0x3C, 0x3C: 0x3D, 0x3D: 0x3E, 0x3E: 0x3F, 0x3F: 0x40,
            0x40: 0x41, 0x41: 0x42, 0x42: 0x43, 0x43: 0x44, 0x44: 0x57, 0x45: 0x58, // F1–F12
            0x46: 0x137, 0x47: 0x46,                                             // print screen, scroll lock
            0x49: 0x152, 0x4A: 0x147, 0x4B: 0x149, 0x4C: 0x153, 0x4D: 0x14F, 0x4E: 0x151,
            0x4F: 0x14D, 0x50: 0x14B, 0x51: 0x150, 0x52: 0x148,                  // arrows
            0x53: 0x45,                                                          // num lock
            0x54: 0x135, 0x55: 0x37, 0x56: 0x4A, 0x57: 0x4E, 0x58: 0x11C,        // keypad / * - + enter
            0x59: 0x4F, 0x5A: 0x50, 0x5B: 0x51, 0x5C: 0x4B, 0x5D: 0x4C, 0x5E: 0x4D,
            0x5F: 0x47, 0x60: 0x48, 0x61: 0x49, 0x62: 0x52, 0x63: 0x53,          // keypad digits .
            0x64: 0x56, 0x65: 0x15D,                                             // non-US \, menu
            0xE0: 0x1D, 0xE1: 0x2A, 0xE2: 0x38, 0xE3: 0x15B,                     // left ctrl shift alt cmd→win
            0xE4: 0x11D, 0xE5: 0x36, 0xE6: 0x138, 0xE7: 0x15C                    // right ctrl shift alt cmd
        ]
        m.merge(rest) { $1 }
        return m
    }()
}
