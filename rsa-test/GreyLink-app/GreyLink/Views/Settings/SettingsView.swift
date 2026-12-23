// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @AppStorage(SettingsKey.loggingEnabled) private var loggingEnabled = false
    @AppStorage(SettingsKey.logKeystrokes) private var logKeystrokes = true
    @AppStorage(SettingsKey.logStripANSI) private var logStripANSI = true
    @AppStorage(SettingsKey.logTimestamps) private var logTimestamps = true
    @AppStorage(SettingsKey.terminalFontSize) private var fontSize = 13.0
    @AppStorage(SettingsKey.terminalType) private var terminalType = "xterm-256color"
    @AppStorage(SettingsKey.requireUnlock) private var requireUnlock = false
    @AppStorage(RDPSessionModel.useExternalKey) private var rdpUseExternal = false
    @State private var downloadFolderName: String? = LocalBrowserModel.savedFolderName
    @State private var choosingDownloadFolder = false
    @EnvironmentObject private var knownHosts: KnownHostsStore
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var globalMacros: GlobalMacroStore
    @State private var confirmEnableSync = false
    @State private var confirmRemoveFromICloud = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $loggingEnabled) {
                    Label("Log all sessions", systemImage: "record.circle")
                }
                .tint(.red)
                Toggle("Record typed input", isOn: $logKeystrokes)
                    .disabled(!loggingEnabled)
                Toggle("Plain text (remove terminal codes)", isOn: $logStripANSI)
                    .disabled(!loggingEnabled)
                Toggle("Time-stamp each line", isOn: $logTimestamps)
                    .disabled(!loggingEnabled || !logStripANSI)
                NavigationLink {
                    LogsView()
                } label: {
                    Label("View Session Logs", systemImage: "doc.text.magnifyingglass")
                }
            } header: {
                Text("Session Logging")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Each SSH, SCP and RDP session is saved to CONNECTION-YYYY-MM-DD-HHMM.log, for example \(SessionLogger.fileName(connectionName: "Prod-Web01")).")
                    Text("Typed input can include passwords you enter at remote prompts (for example sudo). Logs stay on this device and are visible in the Files app.")
                }
            }

            Section {
                LabeledContent("Download folder", value: downloadFolderName ?? "Not chosen yet")
                Button(downloadFolderName == nil ? "Choose Downloads Folder…" : "Change Folder…") { choosingDownloadFolder = true }
            } header: {
                Text("File Transfers (SCP)")
            } footer: {
                Text("SCP downloads go to your Downloads folder. iOS only lets GreyLink use it after you pick it once: open Downloads in iCloud Drive or On My iPhone, then tap Open. Applies to new SCP sessions.")
            }

            Section {
                LabeledContent("Built-in RDP engine", value: RDPEngine.isAvailable ? "FreeRDP \(RDPEngine.version)" : "Not included in this build")
                Toggle("Open RDP in Windows App", isOn: $rdpUseExternal)
            } header: {
                Text("Remote Desktop")
            } footer: {
                Text(RDPEngine.isAvailable
                     ? "GreyLink runs RDP sessions itself. Turn this on to hand them to Microsoft Windows App instead."
                     : "The FreeRDP engine wasn't linked into this build, so RDP sessions open in Microsoft Windows App. In Xcode, use File › Packages › Resolve Package Versions, then build again.")
            }

            Section("Terminal") {
                NavigationLink {
                    GlobalMacrosView()
                } label: {
                    HStack {
                        Label("Global Macros", systemImage: "text.badge.plus")
                        Spacer()
                        Text("\(globalMacros.definedMacros.count) of \(GlobalMacroStore.slotCount)")
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                Stepper(value: $fontSize, in: 8...28, step: 1) {
                    HStack {
                        Text("Text size")
                        Spacer()
                        Text("\(Int(fontSize)) pt").foregroundStyle(Theme.secondaryText)
                    }
                }
                Picker("Terminal type", selection: $terminalType) {
                    Text("xterm-256color").tag("xterm-256color")
                    Text("xterm").tag("xterm")
                    Text("vt100").tag("vt100")
                }
            }

            Section {
                Toggle("Require Face ID / Touch ID / passcode", isOn: $requireUnlock)
                NavigationLink {
                    KnownHostsView()
                } label: {
                    HStack {
                        Label("Known Hosts", systemImage: "checkmark.shield")
                        Spacer()
                        Text("\(knownHosts.entries.count)").foregroundStyle(Theme.secondaryText)
                    }
                }
            } header: {
                Text("Security")
            } footer: {
                Text("GreyLink locks when it goes to the background.")
            }

            Section {
                Toggle(isOn: Binding(get: { cloud.enabled },
                                     set: { on in if on { confirmEnableSync = true } else { cloud.setEnabled(false) } })) {
                    Label("Sync with iCloud", systemImage: "key.icloud")
                }
                if cloud.enabled {
                    if let error = cloud.lastError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else if let last = cloud.lastSync {
                        LabeledContent("Last synced") {
                            Text(last, format: .dateTime.hour().minute().second())
                        }
                    }
                    Button { cloud.syncNow() } label: { Label("Sync Now", systemImage: "arrow.triangle.2.circlepath") }
                }
                Button(role: .destructive) { confirmRemoveFromICloud = true } label: {
                    Label("Remove GreyLink Data from iCloud…", systemImage: "icloud.slash")
                }
            } header: {
                Text("iCloud Sync")
            } footer: {
                Text("Syncs saved logins, SSH keys, connections and global macros to your other devices through iCloud Keychain, which is end-to-end encrypted: Apple can't read them, and GreyLink has no server. iCloud Keychain must be on for your Apple Account (Settings › your name › iCloud › Passwords and Keychain). Turning sync off keeps everything on this device. Known hosts, settings and session logs don't sync.")
            }
            .confirmationDialog("Sync with iCloud?", isPresented: $confirmEnableSync, titleVisibility: .visible) {
                Button("Turn On Sync") { cloud.setEnabled(true) }
            } message: {
                Text("Your saved logins, including passwords and SSH private keys, and your connections will be stored in iCloud Keychain. They'll appear on every device signed in to your Apple Account where GreyLink has sync on. Logins and connections already on this device are merged with those from your other devices.")
            }
            .confirmationDialog("Remove GreyLink data from iCloud?", isPresented: $confirmRemoveFromICloud,
                                titleVisibility: .visible) {
                Button("Remove from iCloud", role: .destructive) { cloud.deleteFromICloud() }
            } message: {
                Text("Deletes GreyLink's synced logins, SSH keys and connections from iCloud Keychain and turns sync off here. This device keeps its own copies. Other devices that still have sync on will remove them too.")
            }

            Section {
                VStack(spacing: 10) {
                    LogoMark(size: 72)
                    Text(AppInfo.name).font(.title3.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text(AppInfo.motto).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    Text("Version \(AppInfo.version)").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                NavigationLink {
                    AboutView()
                } label: {
                    LabeledContent("About GreyLink", value: AppInfo.version)
                }
                NavigationLink("Acknowledgements") { AcknowledgementsView() }
            } header: {
                Text("About")
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $choosingDownloadFolder) {
            FolderPicker { url in
                if LocalBrowserModel.saveBookmark(for: url) {
                    downloadFolderName = LocalBrowserModel.savedFolderName ?? url.lastPathComponent
                }
            }
            .ignoresSafeArea()
        }
    }
}

struct KnownHostsView: View {
    @EnvironmentObject private var knownHosts: KnownHostsStore

    var body: some View {
        List {
            if knownHosts.entries.isEmpty {
                Text("No trusted hosts yet. Hosts are added the first time you trust their key.")
                    .foregroundStyle(Theme.secondaryText)
            }
            ForEach(knownHosts.entries.sorted { $0.endpoint < $1.endpoint }) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.endpoint).font(.body.weight(.medium))
                    Text("\(entry.keyType)  \(entry.fingerprint)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .textSelection(.enabled)
                }
                .swipeActions {
                    Button(role: .destructive) { knownHosts.remove(endpoint: entry.endpoint) } label: {
                        Label("Forget", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("Known Hosts")
    }
}

struct AcknowledgementsView: View {
    var body: some View {
        List {
            ack("SwiftNIO SSH", "Apple Inc. — Apache License 2.0", "SSH transport, authentication and channels. Included with GreyLink's changes for RSA keys.")
            ack("Swift Crypto", "Apple Inc. — Apache License 2.0", "RSA signatures for older SSH servers.")
            ack("SwiftNIO & NIO Transport Services", "Apple Inc. — Apache License 2.0", "Networking on Network.framework.")
            ack("SwiftTerm", "Miguel de Icaza — MIT License", "VT100/xterm terminal emulator.")
            ack("FreeRDP", "FreeRDP project — Apache License 2.0", "Built-in Remote Desktop (RDP) client.")
            ack("OpenSSL", "OpenSSL project — Apache License 2.0", "TLS and cryptography for RDP.")
            ack("Microsoft Windows App", "Microsoft", "Optional: RDP sessions can be handed to it via the rdp:// URI scheme.")
        }
        .navigationTitle("Acknowledgements")
    }

    private func ack(_ name: String, _ license: String, _ purpose: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.body.weight(.medium))
            Text(license).font(.caption).foregroundStyle(Theme.secondaryText)
            Text(purpose).font(.caption)
        }
    }
}
