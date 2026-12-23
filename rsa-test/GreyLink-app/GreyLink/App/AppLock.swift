// Copyright © 2026 GreyXI LLC. All rights reserved.

import Foundation
import LocalAuthentication

/// Optional Face ID / Touch ID / passcode lock, enabled in Settings.
@MainActor
final class AppLock: ObservableObject {
    @Published var isLocked: Bool
    @Published var lastError: String?

    init() {
        isLocked = UserDefaults.standard.bool(forKey: SettingsKey.requireUnlock)
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKey.requireUnlock) }

    func lockIfEnabled() {
        if isEnabled { isLocked = true }
    }

    func unlock() async {
        guard isEnabled else { isLocked = false; return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode set on the device: nothing to authenticate against.
            isLocked = false
            return
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                      localizedReason: "Unlock GreyLink to access your connections.")
            if ok { isLocked = false; lastError = nil }
        } catch {
            lastError = error.localizedDescription
        }
    }
}
