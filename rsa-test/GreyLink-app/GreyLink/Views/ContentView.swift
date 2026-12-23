// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

enum SidebarItem: Hashable {
    case connection(UUID)
    case session(UUID)
    case credentials
    case sshKeys
    case logs
    case settings
    case about
}

/// Adaptive shell: a split view on iPad and the unfolded iPhone Duo,
/// which collapses to a single navigation stack on the folded outer display / iPhone.
struct ContentView: View {
    @EnvironmentObject private var connections: ConnectionStore
    @State private var selection: SidebarItem?
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var showNewConnection = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(selection: $selection, showNewConnection: $showNewConnection)
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        } detail: {
            NavigationStack {
                DetailView(selection: $selection, showNewConnection: $showNewConnection)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $showNewConnection) {
            ConnectionEditorView(connection: nil) { saved in
                selection = .connection(saved.id)
            }
        }
    }
}

struct DetailView: View {
    @EnvironmentObject private var sessions: SessionManager
    @Binding var selection: SidebarItem?
    @Binding var showNewConnection: Bool

    var body: some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                // Tabs for every open session, shown whenever at least one is open.
                if !sessions.sessions.isEmpty {
                    SessionTabBar(selection: $selection)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: sessions.sessions.isEmpty)
    }

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .none:
            WelcomeView { showNewConnection = true }
        case .connection(let id):
            ConnectionDetailView(connectionID: id, selection: $selection)
        case .session(let id):
            if let session = sessions.session(id: id) {
                SessionContainerView(session: session, selection: $selection)
                    .id(id)
            } else {
                ContentUnavailableView("Session closed", systemImage: "bolt.horizontal.circle",
                                       description: Text("Pick a connection to start a new session."))
            }
        case .credentials:
            CredentialListView()
        case .sshKeys:
            SSHKeyListView()
        case .logs:
            LogsView()
        case .settings:
            SettingsView()
        case .about:
            AboutView()
        }
    }
}
