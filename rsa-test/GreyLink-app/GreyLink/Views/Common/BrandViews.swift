// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct SplashView: View {
    @State private var appear = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 18) {
                LogoMark(size: 120)
                    .scaleEffect(appear ? 1 : 0.86)
                Text(AppInfo.name)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.accent)
                Text(AppInfo.motto)
                    .font(.headline.weight(.regular))
                    .foregroundStyle(Theme.secondaryText)
            }
            .opacity(appear ? 1 : 0)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.6)) { appear = true } }
    }
}

struct LockScreenView: View {
    @EnvironmentObject private var lock: AppLock

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 18) {
                LogoMark(size: 90)
                Text("GreyLink is locked").font(.title3.weight(.semibold))
                if let error = lock.lastError {
                    Text(error).font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                }
                Button {
                    Task { await lock.unlock() }
                } label: {
                    Label("Unlock", systemImage: "faceid").frame(minWidth: 160)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
            }
            .padding()
        }
    }
}

/// Small brand block shown at the top of the sidebar.
struct BrandHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            LogoMark(size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppInfo.name).font(.headline).foregroundStyle(Theme.accent)
                Text(AppInfo.motto).font(.caption).foregroundStyle(Theme.secondaryText)
                Text(AppInfo.version).font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Shown in the detail column when nothing is selected (iPad / unfolded iPhone Duo).
struct WelcomeView: View {
    var onNewConnection: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            LogoMark(size: 110)
            Text(AppInfo.name).font(.largeTitle.weight(.semibold)).foregroundStyle(Theme.accent)
            Text(AppInfo.motto).font(.title3).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 18) {
                ForEach(ConnectionProtocol.allCases) { kind in
                    VStack(spacing: 6) {
                        ProtocolIcon(kind: kind, size: 46)
                        Text(kind.displayName).font(.caption.weight(.semibold))
                    }
                }
            }
            .padding(.top, 8)
            Button(action: onNewConnection) {
                Label("New Connection", systemImage: "plus").frame(minWidth: 180)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .padding(.top, 8)
            Text(AppInfo.version)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}
