// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import QuickLook

struct SCPSessionView: View {
    @ObservedObject var model: SCPSessionModel
    var onClose: () -> Void

    var body: some View {
        ZStack {
            if model.status == .connected {
                SCPBrowserView(model: model, local: model.local, onClose: onClose)
            } else {
                Theme.background.ignoresSafeArea()
                if case .disconnected(let reason) = model.status {
                    Panel {
                        VStack(spacing: 12) {
                            Image(systemName: "bolt.slash").font(.largeTitle).foregroundStyle(Theme.secondaryText)
                            Text(reason ?? "Disconnected").font(.headline)
                            HStack {
                                Button("Close", action: onClose).buttonStyle(.bordered)
                                Button("Reconnect") { model.status = .idle; model.start() }
                                    .buttonStyle(.borderedProminent).foregroundStyle(.black)
                            }
                        }
                    }
                    .padding()
                }
                SSHStatusOverlay(model: model, onClose: onClose).padding()
            }
        }
        .navigationTitle(model.connection.name)
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) { SecurityWarningBanner(model: model) }
        .hostKeyPrompt(for: model)
    }
}

// MARK: - Two-pane browser

/// Remote files on top, files on this device below, and a transfer bar in between:
/// select on either side, then tap ↓ Download or ↑ Upload. Drag the bar to resize.
private struct SCPBrowserView: View {
    @ObservedObject var model: SCPSessionModel
    @ObservedObject var local: LocalBrowserModel
    var onClose: () -> Void

    private enum Side { case remote, local }
    private enum ImportMode { case uploadFiles, uploadFolder }
    private enum RenameTarget: Identifiable {
        case remote(RemoteEntry), local(LocalEntry)
        var id: String {
            switch self { case .remote(let e): return "r:" + e.name; case .local(let e): return "l:" + e.url.path }
        }
        var name: String {
            switch self { case .remote(let e): return e.name; case .local(let e): return e.name }
        }
    }
    private enum DeleteTarget { case remote([RemoteEntry]), local([LocalEntry]) }

    @AppStorage("scp.split") private var split: Double = 0.5
    @GestureState private var dragDelta: CGFloat = 0
    /// The transfer bar grows to show live progress while anything is transferring.
    private var barHeight: CGFloat { model.visibleTransfers.isEmpty ? 66 : 176 }

    @State private var importing = false
    @State private var importMode: ImportMode = .uploadFiles
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var dropTargeted = false
    @State private var showTransfers = false
    @State private var newFolderSide: Side?
    @State private var newFolderName = ""
    @State private var renaming: RenameTarget?
    @State private var renameText = ""
    @State private var deleting: DeleteTarget?
    @State private var goTo = false
    @State private var goToPath = ""
    @State private var localPreview: URL?
    @State private var askedForFolder = false

    // The body is split into stages so the compiler can type-check each one quickly.
    var body: some View {
        alerts(dialogs(viewers(pickers(layout))))
    }

    private var layout: some View {
        GeometryReader { geo in
            let available = max(geo.size.height - barHeight, 200)
            let top = min(max(available * split + dragDelta, available * 0.2), available * 0.8)
            VStack(spacing: 0) {
                remotePane
                    .frame(height: top)
                transferBar
                    .frame(height: barHeight)
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .updating($dragDelta) { value, state, _ in state = value.translation.height }
                            .onEnded { value in
                                split = Double(min(max((available * split + value.translation.height) / available, 0.2), 0.8))
                            }
                    )
                localPane
                    .frame(maxHeight: .infinity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.visibleTransfers.isEmpty)
        .toolbar { toolbar }
    }

    private func pickers(_ content: some View) -> some View {
        content
        .fileImporter(isPresented: $importing, allowedContentTypes: importMode == .uploadFiles ? [.item] : [.folder],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.upload(urls) }
        }
        // The Downloads folder: iOS requires the user to pick it once; ask on first use.
        .sheet(isPresented: $local.requestFolder) {
            FolderPicker { url in model.localFolderChosen(url) }
                .ignoresSafeArea()
        }
        .onAppear {
            if !local.hasFolder && !askedForFolder {
                askedForFolder = true
                local.requestFolder = true
            }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 50, matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await model.uploadPhotos(items); photoItems = [] }
        }
    }

    private var shareItem: Binding<IdentifiedURL?> {
        Binding(get: { model.shareURL.map(IdentifiedURL.init) }, set: { model.shareURL = $0?.url })
    }
    private var exportItem: Binding<IdentifiedURL?> {
        Binding(get: { model.exportURL.map(IdentifiedURL.init) }, set: { model.exportURL = $0?.url })
    }
    private var conflictShown: Binding<Bool> {
        Binding(get: { model.conflict != nil }, set: { if !$0 { model.conflict = nil } })
    }
    private var newFolderShown: Binding<Bool> {
        Binding(get: { newFolderSide != nil }, set: { if !$0 { newFolderSide = nil } })
    }
    private var renameShown: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }
    private var deleteShown: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }
    private var errorShown: Binding<Bool> {
        Binding(get: { model.actionError != nil || local.error != nil },
                set: { if !$0 { model.actionError = nil; local.error = nil } })
    }
    private var conflictMessage: String {
        let names = model.conflict?.existing ?? []
        return names.prefix(5).joined(separator: ", ") + (names.count > 5 ? "…" : "")
    }
    private var newFolderMessage: String {
        newFolderSide == .remote ? "On \(model.connection.name), in \(model.remotePath)"
                                 : "On this device, in \(local.current.lastPathComponent)"
    }

    private func viewers(_ content: some View) -> some View {
        content
        .quickLookPreview($model.previewURL)
        .sheet(item: shareItem) { item in
            ActivityView(items: [item.url]).ignoresSafeArea()
        }
        .sheet(item: exportItem) { item in
            DocumentExporter(url: item.url).ignoresSafeArea()
        }
        .sheet(isPresented: $showTransfers) { TransfersSheet(model: model) }
    }

    private func dialogs(_ content: some View) -> some View {
        content
        .confirmationDialog(conflictTitle, isPresented: conflictShown,
                            titleVisibility: .visible) {
            Button("Replace") { model.resolveConflict(.replace) }
            Button("Keep Both") { model.resolveConflict(.keepBoth) }
            Button("Skip Existing") { model.resolveConflict(.skip) }
            Button("Cancel", role: .cancel) { model.conflict = nil }
        } message: {
            Text(conflictMessage)
        }
        .confirmationDialog(deleteTitle, isPresented: deleteShown, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                switch deleting {
                case .remote(let items): model.remoteSelection.removeAll(); Task { await model.delete(items) }
                case .local(let items): local.delete(items)
                case .none: break
                }
                deleting = nil
            }
        } message: {
            Text(deleteMessage)
        }
    }

    private func alerts(_ content: some View) -> some View {
        content
        .alert("New Folder", isPresented: newFolderShown) {
            TextField("Folder name", text: $newFolderName).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Create") {
                if newFolderSide == .remote { Task { await model.makeFolder(named: newFolderName) } } else { local.makeFolder(named: newFolderName) }
                newFolderSide = nil
            }
            Button("Cancel", role: .cancel) { newFolderSide = nil }
        } message: {
            Text(newFolderMessage)
        }
        .alert("Rename", isPresented: renameShown) {
            TextField("Name", text: $renameText).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Rename") {
                switch renaming {
                case .remote(let e): Task { await model.rename(e, to: renameText) }
                case .local(let e): local.rename(e, to: renameText)
                case .none: break
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("Go to Folder", isPresented: $goTo) {
            TextField("/path/to/folder", text: $goToPath).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Open") { Task { await model.open(goToPath) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Something went wrong", isPresented: errorShown) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.actionError ?? local.error ?? "") }
    }

    // MARK: Remote pane

    private var remotePane: some View {
        VStack(spacing: 0) {
            PaneHeader(icon: "server.rack", title: model.connection.name, tint: Theme.tint(for: .scp),
                       selectedCount: model.remoteSelection.count) {
                PathCrumbs(crumbs: model.breadcrumbs.map { ($0.0, $0.1) }, canGoUp: model.remotePath != "/",
                           busy: model.isListing,
                           onUp: { Task { await model.goUp() } },
                           onSelect: { path in Task { await model.open(path) } })
            } menu: {
                Section("Upload into \(lastComponent(model.remotePath))") {
                    Button { importMode = .uploadFiles; importing = true } label: { Label("Files…", systemImage: "doc") }
                    Button { pickingPhotos = true } label: { Label("Photos & Videos…", systemImage: "photo.on.rectangle") }
                    Button { importMode = .uploadFolder; importing = true } label: { Label("Folder…", systemImage: "folder") }
                }
                Button { newFolderName = ""; newFolderSide = .remote } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                selectionButtons(all: model.entries.map(\.id), selected: model.remoteSelection) { model.remoteSelection = $0 }
                Button { goToPath = model.remotePath; goTo = true } label: { Label("Go to Folder…", systemImage: "arrow.right.circle") }
                Button { Task { await model.open("~") } } label: { Label("Home Folder", systemImage: "house") }
                Button { Task { await model.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }

            List {
                ForEach(model.entries) { entry in remoteRow(entry) }
                if model.entries.isEmpty && !model.isListing {
                    Label(model.listError ?? "Empty folder. Drop files here, or upload from below.", systemImage: "tray")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
            .listStyle(.plain)
            .refreshable { await model.refresh() }
            .overlay { if dropTargeted { DropHighlight(path: model.remotePath) } }
            .onDrop(of: [.data, .folder], isTargeted: $dropTargeted) { model.uploadDropped($0) }
        }
    }

    private func remoteRow(_ entry: RemoteEntry) -> some View {
        let path = model.remotePath(for: entry)
        let selected = model.remoteSelection.contains(entry.id)
        let transfer = model.transfers.first { $0.remotePath == path && $0.direction == .download && $0.state == .running }
        return SelectableRow(icon: entry.systemImage, iconTint: entry.isDirectory ? Theme.tint(for: .scp) : Theme.secondaryText,
                             name: entry.name, subtitle: subtitle(size: entry.size, date: entry.modified, link: entry.isSymlink),
                             isFolder: entry.isDirectory, isSelected: selected,
                             progress: transfer.map { $0.fraction ?? -1 }, done: model.downloaded[path] != nil,
                             onToggle: { model.toggleRemote(entry) },
                             onTap: { if entry.isDirectory || entry.isSymlink { Task { await model.activate(entry) } } else { model.toggleRemote(entry) } })
            .swipeActions(edge: .leading) {
                Button { model.download([entry]) } label: { Label("Download", systemImage: "arrow.down.circle") }
                    .tint(.green)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { deleting = .remote([entry]) } label: { Label("Delete", systemImage: "trash") }
                Button { renameText = entry.name; renaming = .remote(entry) } label: { Label("Rename", systemImage: "pencil") }
                    .tint(.gray)
            }
            .contextMenu {
                if entry.isDirectory {
                    Button { Task { await model.activate(entry) } } label: { Label("Open", systemImage: "folder") }
                } else {
                    Button { model.perform(.preview, on: entry) } label: { Label("Quick Look", systemImage: "eye") }
                    Button { model.perform(.share, on: entry) } label: { Label("Share…", systemImage: "square.and.arrow.up") }
                    Button { model.perform(.saveToFiles, on: entry) } label: { Label("Save to Files…", systemImage: "folder.badge.plus") }
                }
                Button { model.download([entry]) } label: {
                    Label("Download to \(local.hasFolder ? local.current.lastPathComponent : "Downloads")", systemImage: "arrow.down.circle")
                }
                Divider()
                Button { renameText = entry.name; renaming = .remote(entry) } label: { Label("Rename", systemImage: "pencil") }
                Button { UIPasteboard.general.string = path } label: { Label("Copy Path", systemImage: "doc.on.doc") }
                Button(role: .destructive) { deleting = .remote([entry]) } label: { Label("Delete", systemImage: "trash") }
            }
    }

    // MARK: Local pane

    private var localPane: some View {
        VStack(spacing: 0) {
            PaneHeader(icon: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone",
                       title: local.hasFolder ? local.rootName : "Downloads — not chosen yet", tint: Theme.accent,
                       selectedCount: local.selection.count) {
                PathCrumbs(crumbs: local.breadcrumbs.map { ($0.0, $0.1.path) }, canGoUp: local.canGoUp, busy: false,
                           onUp: { local.goUp() },
                           onSelect: { path in local.open(URL(fileURLWithPath: path, isDirectory: true)) })
            } menu: {
                Section("Local Folder") {
                    Button { local.requestFolder = true } label: {
                        Label(local.hasFolder ? "Change Folder…" : "Choose Downloads Folder…", systemImage: "arrow.down.circle")
                    }
                }
                Button { newFolderName = ""; newFolderSide = .local } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                selectionButtons(all: local.entries.map(\.url), selected: local.selection) { local.selection = $0 }
                Button { local.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }

            List {
                if !local.hasFolder {
                    DownloadsSetupCard { local.requestFolder = true }
                        .listRowSeparator(.hidden)
                }
                ForEach(local.entries) { entry in localRow(entry) }
                if local.entries.isEmpty && local.hasFolder {
                    Label(local.error ?? "Empty folder. Downloads arrive here.", systemImage: "tray")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
            .listStyle(.plain)
            .refreshable { local.refresh() }
        }
        .quickLookPreview($localPreview)
    }

    private func localRow(_ entry: LocalEntry) -> some View {
        SelectableRow(icon: entry.asRemoteStyleIcon, iconTint: entry.isDirectory ? Theme.accent : Theme.secondaryText,
                      name: entry.name,
                      subtitle: subtitle(size: entry.size, date: entry.modified.map { $0.formatted(date: .abbreviated, time: .shortened) }, link: false),
                      isFolder: entry.isDirectory, isSelected: local.selection.contains(entry.url),
                      progress: nil, done: false,
                      onToggle: { local.toggle(entry) },
                      onTap: { if entry.isDirectory { local.open(entry.url) } else { local.toggle(entry) } })
            .swipeActions(edge: .leading) {
                Button { model.upload([entry.url]) } label: { Label("Upload", systemImage: "arrow.up.circle") }
                    .tint(.blue)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { deleting = .local([entry]) } label: { Label("Delete", systemImage: "trash") }
                Button { renameText = entry.name; renaming = .local(entry) } label: { Label("Rename", systemImage: "pencil") }
                    .tint(.gray)
            }
            .contextMenu {
                if entry.isDirectory {
                    Button { local.open(entry.url) } label: { Label("Open", systemImage: "folder") }
                } else {
                    Button { localPreview = entry.url } label: { Label("Quick Look", systemImage: "eye") }
                    Button { model.shareURL = entry.url } label: { Label("Share…", systemImage: "square.and.arrow.up") }
                }
                Button { model.upload([entry.url]) } label: {
                    Label("Upload to \(lastComponent(model.remotePath))", systemImage: "arrow.up.circle")
                }
                Divider()
                Button { renameText = entry.name; renaming = .local(entry) } label: { Label("Rename", systemImage: "pencil") }
                Button(role: .destructive) { deleting = .local([entry]) } label: { Label("Delete", systemImage: "trash") }
            }
    }

    // MARK: Transfer bar

    private var transferBar: some View {
        VStack(spacing: 8) {
            if !model.visibleTransfers.isEmpty {
                LiveTransferCard(model: model) { showTransfers = true }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            transferButtons
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
    }

    private var transferButtons: some View {
        HStack(spacing: 10) {
            TransferButton(title: "Download", systemImage: "arrow.down.circle.fill", count: model.remoteSelection.count,
                           destination: "to \(local.hasFolder ? local.current.lastPathComponent : "Downloads")", prominent: true) {
                model.downloadRemoteSelection()
            }
            Button { showTransfers = true } label: {
                VStack(spacing: 5) {
                    Capsule().fill(Theme.stroke).frame(width: 36, height: 5)
                    Image(systemName: "list.bullet.rectangle").font(.caption).foregroundStyle(Theme.secondaryText)
                    Text("History").font(.system(size: 9)).foregroundStyle(Theme.secondaryText)
                }
                .frame(width: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Transfers")
            TransferButton(title: "Upload", systemImage: "arrow.up.circle.fill", count: local.selection.count,
                           destination: "to \(lastComponent(model.remotePath))", prominent: true) {
                model.uploadLocalSelection()
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.isLogging { RecordingBadge() }
            Menu {
                Button { showTransfers = true } label: { Label("Transfers", systemImage: "arrow.up.arrow.down") }
                Button { split = 0.5 } label: { Label("Even Split", systemImage: "rectangle.split.1x2") }
                if let url = model.logFileURL {
                    ShareLink(item: url) { Label("Share Current Log", systemImage: "doc.text") }
                }
                Divider()
                Button(role: .destructive) { model.disconnect() } label: { Label("Disconnect", systemImage: "bolt.slash") }
                Button(role: .destructive, action: onClose) { Label("Close Session", systemImage: "xmark.circle") }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    // MARK: Helpers

    @ViewBuilder
    private func selectionButtons<ID: Hashable>(all: [ID], selected: Set<ID>, set: @escaping (Set<ID>) -> Void) -> some View {
        if selected.isEmpty {
            Button { set(Set(all)) } label: { Label("Select All", systemImage: "checklist") }
                .disabled(all.isEmpty)
        } else {
            Button { set([]) } label: { Label("Deselect All", systemImage: "circle") }
        }
    }

    private func subtitle(size: Int64?, date: String?, link: Bool) -> String? {
        var parts: [String] = []
        if let size { parts.append(SCPSessionModel.format(bytes: size)) }
        if let date { parts.append(date) }
        if link { parts.append("link") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func lastComponent(_ path: String) -> String {
        path == "/" ? "/" : (path.split(separator: "/").last.map(String.init) ?? path)
    }

    private var conflictTitle: String {
        let n = model.conflict?.existing.count ?? 0
        return n == 1 ? "“\(model.conflict?.existing.first ?? "")” already exists on the server" : "\(n) items already exist on the server"
    }

    private var deleteTitle: String {
        switch deleting {
        case .remote(let items): return items.count == 1 ? "Delete “\(items[0].name)” from the server?" : "Delete \(items.count) items from the server?"
        case .local(let items): return items.count == 1 ? "Delete “\(items[0].name)” from this device?" : "Delete \(items.count) items from this device?"
        case .none: return ""
        }
    }

    private var deleteMessage: String {
        let hasFolder: Bool
        switch deleting {
        case .remote(let items): hasFolder = items.contains(where: \.isDirectory)
        case .local(let items): hasFolder = items.contains(where: \.isDirectory)
        case .none: hasFolder = false
        }
        return hasFolder ? "Folders are deleted with everything inside them. This can't be undone." : "This can't be undone."
    }
}

// MARK: - Pane pieces

/// Title row for a pane: icon, name, selection count, and a ••• menu; path below.
private struct PaneHeader<Path: View, MenuContent: View>: View {
    let icon: String
    let title: String
    let tint: Color
    let selectedCount: Int
    @ViewBuilder var path: Path
    @ViewBuilder var menu: MenuContent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if selectedCount > 0 {
                    Text("\(selectedCount) selected")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(tint.opacity(0.18), in: Capsule())
                        .foregroundStyle(tint)
                }
                Spacer()
                Menu { menu } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
            }
            path
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Theme.surface)
    }
}

/// Up button plus tappable path segments, scrolled to the end.
private struct PathCrumbs: View {
    let crumbs: [(String, String)]
    let canGoUp: Bool
    let busy: Bool
    var onUp: () -> Void
    var onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onUp) { Image(systemName: "chevron.up.circle.fill") }
                .buttonStyle(.borderless)
                .disabled(!canGoUp)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                            if index > 0 && !(index == 1 && crumbs[0].0 == "/") {
                                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(Theme.secondaryText)
                            }
                            Button(crumb.0) { onSelect(crumb.1) }
                                .font(.system(.caption, design: .monospaced))
                                .buttonStyle(.borderless)
                                .foregroundStyle(index == crumbs.count - 1 ? Theme.accent : Theme.secondaryText)
                                .id(index)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(crumbs.count - 1, anchor: .trailing) }
                .onChange(of: crumbs.map(\.1)) { _, _ in proxy.scrollTo(crumbs.count - 1, anchor: .trailing) }
            }
            if busy { ProgressView().controlSize(.mini) }
        }
    }
}

/// A file or folder row with a selection circle.
/// Tap the circle to select; tap the row to open a folder or select a file.
private struct SelectableRow: View {
    let icon: String
    let iconTint: Color
    let name: String
    let subtitle: String?
    let isFolder: Bool
    let isSelected: Bool
    /// nil = not transferring, -1 = indeterminate, 0…1 = fraction
    let progress: Double?
    let done: Bool
    var onToggle: () -> Void
    var onTap: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Theme.accent : Theme.stroke)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isSelected ? "Deselect \(name)" : "Select \(name)")

            Button(action: onTap) {
                HStack(spacing: 10) {
                    Image(systemName: icon).foregroundStyle(iconTint).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                        if let subtitle {
                            Text(subtitle).font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if let progress {
                        if progress >= 0 {
                            ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } else if done {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                    } else if isFolder {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.secondaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(isSelected ? Theme.accent.opacity(0.12) : Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 12))
    }
}

/// One half of the transfer bar.
private struct TransferButton: View {
    let title: String
    let systemImage: String
    let count: Int
    let destination: String
    let prominent: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).font(.title2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(count > 0 ? "\(title) \(count)" : title).font(.subheadline.weight(.semibold))
                    Text(destination).font(.caption2).lineLimit(1).truncationMode(.middle).opacity(0.75)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .foregroundStyle(count > 0 ? Color.black : Theme.secondaryText)
            .background(count > 0 ? Theme.accent : Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .accessibilityHint(count == 0 ? "Select items first" : "\(title)s \(count) item(s) \(destination)")
    }
}

private struct DropHighlight: View {
    let path: String
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                Label("Drop to upload to \(path)", systemImage: "arrow.up.doc.fill")
                    .font(.headline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(8)
            .allowsHitTesting(false)
    }
}

private struct TransfersSheet: View {
    @ObservedObject var model: SCPSessionModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
            List {
                if model.transfers.isEmpty {
                    Text("No transfers yet.").foregroundStyle(Theme.secondaryText)
                }
                ForEach(model.transfers) { t in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: t.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                            Text(t.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            switch t.state {
                            case .running:
                                Button { model.cancel(t.id) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.borderless).foregroundStyle(Theme.secondaryText)
                                    .accessibilityLabel("Cancel")
                            case .done:
                                if let url = t.localURL {
                                    Button { dismiss(); model.previewURL = url } label: { Image(systemName: "eye") }.buttonStyle(.borderless)
                                    Button { dismiss(); model.shareURL = url } label: { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                                }
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            case .failed:
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            case .cancelled:
                                Text("Cancelled").font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        if t.state == .running {
                            if let f = t.fraction { ProgressView(value: f) } else { ProgressView() }
                        }
                        Text(detail(t)).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                    }
                    .padding(.vertical, 2)
                }
            }
            }
            .navigationTitle("Transfers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear Finished") { model.clearFinished() }.disabled(!model.transfers.contains(where: \.isFinished))
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    if !model.activeTransfers.isEmpty {
                        Button("Cancel All", role: .destructive) { model.cancelAll() }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func detail(_ t: SCPSessionModel.Transfer) -> String {
        if case .failed(let m) = t.state { return m }
        var s = SCPSessionModel.format(bytes: t.bytes)
        if let total = t.total { s += " of " + SCPSessionModel.format(bytes: total) }
        if t.files > 1 { s += " · \(t.files) files" }
        switch t.state {
        case .running:
            s += t.isStalled ? " · waiting for data…" : " · " + SCPSessionModel.format(speed: t.speed)
            if let left = t.timeRemaining { s += " · \(SCPSessionModel.format(duration: left)) left" }
            if !t.currentName.isEmpty, t.currentName != t.name { s += " · \(t.currentName)" }
        case .done:
            s += " in \(SCPSessionModel.format(duration: t.elapsed)) · \(SCPSessionModel.format(speed: t.averageSpeed)) avg"
        default: break
        }
        s += t.direction == .upload ? " → \(t.remotePath)" : " · from \(t.remotePath)"
        return s
    }
}

// MARK: - UIKit bridges

struct IdentifiedURL: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// "Save to Files…": lets the user pick any folder (iCloud Drive, On My iPhone, a USB drive…).
struct DocumentExporter: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

// MARK: - Live progress

/// Always-visible transfer card in the middle bar. While running: name, percentage, a thick
/// progress bar, amount transferred, speed, time left and "file 2 of 5", with Cancel.
/// When finished it stays up with the final stats (size, files, time, average speed) and,
/// for a single download, Open / Share / Save — until the user taps Close.
private struct LiveTransferCard: View {
    @ObservedObject var model: SCPSessionModel
    var onDetails: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Group {
                if model.activeTransfers.isEmpty {
                    finishedSummary
                } else {
                    runningView
                }
            }
            .padding(10)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(borderColor, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture(perform: onDetails)
            .accessibilityElement(children: .contain)
        }
    }

    private var borderColor: Color {
        if model.activeTransfers.isEmpty {
            return model.visibleTransfers.contains { if case .failed = $0.state { return true }; return false } ? .orange.opacity(0.6) : .green.opacity(0.5)
        }
        return Theme.accent.opacity(0.35)
    }

    // MARK: Running

    private var runningView: some View {
        let running = model.activeTransfers
        let single = running.count == 1 ? running.first : nil
        let fraction = single?.fraction ?? model.overallFraction
        let total = single?.total ?? model.overallTotal
        let bytes = single?.bytes ?? model.overallBytes
        let speed = single?.speed ?? model.overallSpeed
        let stalled = single?.isStalled ?? running.allSatisfy(\.isStalled)
        let left = single?.timeRemaining ?? model.overallTimeRemaining

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: icon(for: running)).font(.headline).foregroundStyle(Theme.accent)
                Text(single.map { "\($0.direction == .upload ? "Uploading" : "Downloading") \($0.name)" } ?? "\(running.count) transfers")
                    .font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let fraction { Text("\(Int(fraction * 100))%").font(.headline.monospacedDigit()) }
                Button {
                    if let single { model.cancel(single.id) } else { model.cancelAll() }
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(single == nil ? "Cancel all transfers" : "Cancel transfer")
            }

            Group {
                if let fraction { ProgressView(value: fraction) } else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
            }
            .progressViewStyle(.linear)
            .tint(Theme.accent)
            .scaleEffect(x: 1, y: 2, anchor: .center)
            .padding(.vertical, 2)

            HStack(spacing: 6) {
                Stat(icon: "internaldrive",
                     text: total.map { "\(SCPSessionModel.format(bytes: bytes)) of \(SCPSessionModel.format(bytes: $0))" } ?? SCPSessionModel.format(bytes: bytes))
                Spacer(minLength: 2)
                Stat(icon: "speedometer", text: stalled ? "waiting…" : SCPSessionModel.format(speed: speed))
                Spacer(minLength: 2)
                Stat(icon: "clock", text: left.map { "\(SCPSessionModel.format(duration: $0)) left" }
                     ?? (stalled ? "\(SCPSessionModel.format(duration: single?.elapsed ?? 0)) elapsed" : "estimating…"))
            }

            Text(detailLine(single: single, running: running))
                .font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
        }
    }

    private func detailLine(single: SCPSessionModel.Transfer?, running: [SCPSessionModel.Transfer]) -> String {
        guard let t = single else { return "\(running.count) transfers running · tap for details" }
        var parts: [String] = []
        if t.itemCount > 1 { parts.append("Item \(min(t.currentIndex, t.itemCount)) of \(t.itemCount)") }
        if !t.currentName.isEmpty, t.currentName != t.name { parts.append(t.currentName) }
        if t.files > 0 { parts.append("\(t.files) file\(t.files == 1 ? "" : "s") done") }
        parts.append(t.direction == .upload ? "→ \(t.remotePath)" : "from \(t.remotePath)")
        return parts.joined(separator: " · ")
    }

    // MARK: Finished

    private var finishedSummary: some View {
        let done = model.visibleTransfers
        let failed = done.filter { if case .failed = $0.state { return true }; return false }
        let single = done.count == 1 ? done.first : nil
        let elapsed = model.visibleElapsed
        let bytes = model.visibleBytes
        let avg = elapsed > 0 ? Double(bytes) / elapsed : 0

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(failed.isEmpty ? .green : .orange)
                Text(finishedTitle(done: done, failed: failed))
                    .font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button("Close") { model.dismissFinished() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            HStack(spacing: 6) {
                Stat(icon: "internaldrive", text: SCPSessionModel.format(bytes: bytes))
                Spacer(minLength: 2)
                Stat(icon: "doc.on.doc", text: "\(model.visibleFiles) file\(model.visibleFiles == 1 ? "" : "s")")
                Spacer(minLength: 2)
                Stat(icon: "clock", text: SCPSessionModel.format(duration: elapsed))
                Spacer(minLength: 2)
                Stat(icon: "speedometer", text: SCPSessionModel.format(speed: avg) + " avg")
            }

            if let error = failed.first, case .failed(let message) = error.state {
                Text(message).font(.caption).foregroundStyle(.orange).lineLimit(2)
            } else if let t = single {
                HStack(spacing: 8) {
                    Text(t.direction == .upload ? "To \(t.remotePath)" : "Saved to \(savedFolder(t))")
                        .font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if t.direction == .download, let url = t.localURL ?? t.savedURLs.first {
                        Button { model.previewURL = url } label: { Label("Open", systemImage: "eye") }
                        Button { model.shareURL = url } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        Button { model.exportURL = url } label: { Label("Save", systemImage: "folder.badge.plus") }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.subheadline)
            }
        }
    }

    private func finishedTitle(done: [SCPSessionModel.Transfer], failed: [SCPSessionModel.Transfer]) -> String {
        if !failed.isEmpty {
            return failed.count == done.count ? "Transfer failed" : "\(done.count - failed.count) of \(done.count) transfers finished"
        }
        if done.count == 1, let t = done.first {
            return "\(t.direction == .upload ? "Uploaded" : "Downloaded") \(t.name)"
        }
        return "\(done.count) transfers complete"
    }

    private func savedFolder(_ t: SCPSessionModel.Transfer) -> String {
        (t.localURL ?? t.savedURLs.first)?.deletingLastPathComponent().lastPathComponent ?? "this device"
    }

    private func icon(for running: [SCPSessionModel.Transfer]) -> String {
        if running.allSatisfy({ $0.direction == .upload }) { return "arrow.up.circle.fill" }
        if running.allSatisfy({ $0.direction == .download }) { return "arrow.down.circle.fill" }
        return "arrow.up.arrow.down.circle.fill"
    }

    private struct Stat: View {
        let icon: String
        let text: String
        var body: some View {
            Label(text, systemImage: icon)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

/// Asks for access to the Files "Downloads" folder, which iOS only grants when the
/// user picks it. Shown until a folder has been chosen.
private struct DownloadsSetupCard: View {
    var choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Choose your Downloads folder", systemImage: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
            Text("iOS needs your OK once. In the picker, open **Downloads** (iCloud Drive or On My iPhone) and tap **Open**. GreyLink remembers it from then on.")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
            Button("Choose Downloads Folder", action: choose)
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                .controlSize(.small)
        }
        .padding(10)
        .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.vertical, 4)
    }
}

/// System folder picker, opened at iCloud Drive › Downloads where iOS allows it.
struct FolderPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    /// iCloud Drive's Downloads folder (where Safari saves by default). The picker runs
    /// outside GreyLink, so it can start there even though GreyLink itself can't read it;
    /// if iCloud Drive is off, iOS ignores the hint and shows its last location.
    static let downloadsHint = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Downloads",
                                   isDirectory: true)

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.directoryURL = Self.downloadsHint
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
