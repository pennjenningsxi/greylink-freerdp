// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// GreyLink's look: the logo's cool grey on near-black.
enum Theme {
    /// Sampled from the logo (#A6ACAF).
    static let accent = Color(red: 166 / 255, green: 172 / 255, blue: 175 / 255)
    static let background = Color.black
    static let surface = Color(white: 0.075)
    static let surfaceRaised = Color(white: 0.12)
    static let stroke = Color(white: 0.22)
    static let secondaryText = Color(white: 0.62)

    static func tint(for kind: ConnectionProtocol) -> Color {
        switch kind {
        case .ssh: return Color(red: 0.62, green: 0.74, blue: 0.80)
        case .scp: return Color(red: 0.64, green: 0.78, blue: 0.70)
        case .rdp: return Color(red: 0.76, green: 0.72, blue: 0.84)
        }
    }

    static func statusColor(_ status: SessionStatus) -> Color {
        switch status {
        case .connected: return .green
        case .connecting: return .yellow
        case .failed: return .red
        case .needsCredentials: return .orange
        case .idle, .disconnected: return secondaryText
        }
    }
}

struct LogoMark: View {
    var size: CGFloat = 64
    var body: some View {
        Image("LogoMark")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel("GreyLink logo")
    }
}

struct ProtocolBadge: View {
    let kind: ConnectionProtocol
    var body: some View {
        Text(kind.displayName)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Theme.tint(for: kind))
            .background(Theme.tint(for: kind).opacity(0.15), in: Capsule())
    }
}

struct ProtocolIcon: View {
    let kind: ConnectionProtocol
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: kind.systemImage)
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(Theme.tint(for: kind))
            .frame(width: size, height: size)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}

struct StatusPill: View {
    let status: SessionStatus
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Theme.statusColor(status)).frame(width: 7, height: 7)
            Text(status.label).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.surfaceRaised, in: Capsule())
    }
}

struct RecordingBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(.red).frame(width: 7, height: 7)
            Text("LOG").font(.caption2.weight(.bold))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.red.opacity(0.15), in: Capsule())
        .accessibilityLabel("Session is being logged")
    }
}

/// A rounded panel used for cards and overlays.
struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(20)
            .frame(maxWidth: 520)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.stroke, lineWidth: 0.5))
    }
}
