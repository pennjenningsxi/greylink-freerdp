// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

@main
@MainActor
struct GreyLinkApp: App {
    @StateObject private var connections: ConnectionStore
    @StateObject private var credentials: CredentialStore
    @StateObject private var knownHosts: KnownHostsStore
    @StateObject private var sessions: SessionManager
    @StateObject private var lock = AppLock()

    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppSettings.registerDefaults()
        let connections = ConnectionStore()
        let credentials = CredentialStore()
        let knownHosts = KnownHostsStore()
        _connections = StateObject(wrappedValue: connections)
        _credentials = StateObject(wrappedValue: credentials)
        _knownHosts = StateObject(wrappedValue: knownHosts)
        SSHKeyStore.shared.migrateLegacyKeys(credentials: credentials)
        CloudSync.shared.attach(connections: connections, credentials: credentials, keys: SSHKeyStore.shared)
        _sessions = StateObject(wrappedValue: SessionManager(connections: connections, credentials: credentials, knownHosts: knownHosts))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(connections)
                .environmentObject(credentials)
                .environmentObject(knownHosts)
                .environmentObject(sessions)
                .environmentObject(SSHKeyStore.shared)
                .environmentObject(lock)
                .environmentObject(CloudSync.shared)
                .environmentObject(GlobalMacroStore.shared)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                lock.lockIfEnabled()
                CloudSync.shared.appWentToBackground()
            }
            if phase == .active { CloudSync.shared.appBecameActive() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var lock: AppLock
    @State private var showSplash = true

    var body: some View {
        ZStack {
            ContentView()
                .opacity(showSplash ? 0 : 1)

            if lock.isLocked && !showSplash {
                LockScreenView()
                    .transition(.opacity)
            }

            if showSplash {
                SplashView()
                    .transition(.opacity)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .task {
            try? await Task.sleep(for: .milliseconds(1300))
            withAnimation(.easeOut(duration: 0.35)) { showSplash = false }
            if lock.isLocked { await lock.unlock() }
        }
    }
}
