// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

/// About GreyLink: logo, motto, and version in "V (B)" form, e.g. "1.0 (3)".
struct AboutView: View {
    @State private var copied = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    LogoMark(size: 110)
                    Text(AppInfo.name)
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                    Text(AppInfo.motto)
                        .font(.headline.weight(.regular))
                        .foregroundStyle(Theme.secondaryText)
                    Button {
                        UIPasteboard.general.string = "\(AppInfo.name) \(AppInfo.version)"
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    } label: {
                        HStack(spacing: 6) {
                            Text("Version \(AppInfo.version)")
                                .font(.title3.monospacedDigit().weight(.medium))
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Version \(AppInfo.marketingVersion), build \(AppInfo.buildNumber). Tap to copy.")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .listRowBackground(Color.clear)
            }

            Section("Version") {
                LabeledContent("Version", value: AppInfo.marketingVersion)
                LabeledContent("Build", value: AppInfo.buildNumber)
                LabeledContent("RDP engine", value: RDPEngine.isAvailable ? "FreeRDP \(RDPEngine.version)" : "Windows App hand-off")
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                LabeledContent("Device", value: UIDevice.current.model)
            }

            Section("What's New in Build 29") {
                Label("Copyright © 2026 GreyXI LLC", systemImage: "c.circle")
            }

            Section("Build 28") {
                Label("SSH keepalives (every 30 s by default, per connection) so idle sessions aren't dropped", systemImage: "waveform.path.ecg")
                Label("Dead connections are detected and show Reconnect instead of hanging", systemImage: "bolt.horizontal.circle")
            }

            Section("Build 27") {
                Label("New terminal theme: Turbo Dark, yellow on dark grey", systemImage: "paintpalette")
            }

            Section("Build 26") {
                Label("SSH: the Esc / Ctrl / arrows row stays at the bottom when the keyboard is hidden", systemImage: "keyboard.badge.ellipsis")
                Label("Turbo theme (renamed) with a darker navy background", systemImage: "paintpalette")
            }

            Section("Build 25") {
                Label("New terminal theme: Turbo Pascal (1980s), yellow on blue", systemImage: "paintpalette")
            }

            Section("Build 24") {
                Label("Terminal colors per SSH connection: themes or custom, with a live preview", systemImage: "paintpalette")
            }

            Section("Build 23") {
                Label("Five named global macros (Settings › Global Macros), listed below each host's macros", systemImage: "text.badge.plus")
            }

            Section("Build 22") {
                Label("SSH: the last lines no longer hide under the keyboard bar", systemImage: "keyboard.chevron.compact.down")
                Label("Three macros per SSH connection, offered wherever Paste is", systemImage: "text.badge.plus")
                Label("Hold without dragging to Paste or insert a macro", systemImage: "hand.tap")
            }

            Section("Build 21") {
                Label("Hold and drag to select terminal text: more reliable, no longer interrupted by scrolling", systemImage: "hand.draw")
            }

            Section("Build 20") {
                Label("Drag to select in the terminal: touch and hold, then drag (or click and drag with a mouse)", systemImage: "text.cursor")
                Label("Copy, Paste to Terminal and Select All when you let go; ⌘C copies", systemImage: "doc.on.doc")
            }

            Section("Build 19") {
                Label("Select Text in SSH sessions: native iOS selection, Copy, and Paste to Terminal", systemImage: "character.cursor.ibeam")
                Label("Paste from the clipboard in the Session menu", systemImage: "doc.on.clipboard")
            }

            Section("Build 18") {
                Label("Logins: unused logins are tagged, and can be deleted all at once", systemImage: "person.badge.minus")
            }

            Section("Build 17") {
                Label("Optional iCloud sync for logins, SSH keys and connections, through end-to-end encrypted iCloud Keychain", systemImage: "key.icloud")
            }

            Section("Build 16") {
                Label("Session tabs across the top: run SSH, SCP and RDP sessions side by side", systemImage: "rectangle.stack")
                Label("+ opens a new session; long-press a tab for more; drag to reorder", systemImage: "plus.rectangle.on.rectangle")
            }

            Section("Build 15") {
                Label("RDP mouse pointer: move it with a finger (like a trackpad), Apple Pencil or a mouse", systemImage: "cursorarrow.motionlines")
                Label("Tap = click, tap twice = double-click, tap then hold = long press and drag", systemImage: "hand.tap")
            }

            Section("Build 14") {
                Label("RSA keys for older servers: import, generate RSA 3072, and RSA server keys", systemImage: "key.horizontal")
                Label("Warnings for SHA-1 (ssh-rsa) and RSA keys under 2048 bits", systemImage: "exclamationmark.shield")
                Label("Plain-language SSH errors instead of “NIOSSH error”", systemImage: "text.bubble")
            }

            Section("Build 13") {
                Label("SCP session logs list only the files transferred and their stats", systemImage: "doc.text")
            }

            Section("Build 12") {
                Label("Downloads folder only, chosen once with the system picker", systemImage: "arrow.down.circle")
                Label("Finished transfers stay on screen with their stats until you close them", systemImage: "checkmark.circle")
                Label("Multiple files transfer as one batch with combined progress", systemImage: "doc.on.doc")
            }

            Section("Build 11") {
                Label("SCP downloads go to your Downloads folder", systemImage: "arrow.down.circle")
                Label("Live transfer progress: speed, amount transferred and time left", systemImage: "speedometer")
            }

            Section("Build 10") {
                Label("Two-pane SCP: server files above, device files below, Download and Upload in between", systemImage: "rectangle.split.1x2")
            }

            Section("Build 9") {
                Label("Easier SCP: tap to download, drag and drop to upload, Photos and folders, open, share or save downloads", systemImage: "arrow.up.arrow.down.circle")
            }

            Section("Build 8") {
                Label("The built-in RDP engine now downloads automatically with the project; no setup script", systemImage: "shippingbox")
            }

            Section("Build 7") {
                Label("Built-in Remote Desktop: RDP sessions now run inside GreyLink", systemImage: "display")
                Label("Close button next to Reconnect when an SSH session ends", systemImage: "xmark.circle")
            }

            Section("Build 6") {
                Label("Fixed smeared or blurry SSH lines after pressing Enter", systemImage: "textformat")
                Label("Clearer message when Windows App isn't installed for RDP", systemImage: "display")
            }

            Section("Build 5") {
                Label("RDP sessions launch again (fixed “Could not build the RDP address”), with a .rdp file option", systemImage: "display")
                Label("Crisper SSH text: pixel-aligned rows and scroll positions, plus Refresh Display", systemImage: "textformat")
            }

            Section("Build 4") {
                Label("Bundle identifier is now com.greyxi.GreyLink", systemImage: "app.badge")
            }

            Section("Build 3") {
                Label("About screen with version and build", systemImage: "info.circle")
                Label("Sharper SSH terminal text when resizing, folding or returning to the app", systemImage: "textformat")
            }

            Section {
                NavigationLink("Acknowledgements") { AcknowledgementsView() }
            } footer: {
                Text(AppInfo.copyright)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
