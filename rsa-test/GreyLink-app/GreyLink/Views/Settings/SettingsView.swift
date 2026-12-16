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
