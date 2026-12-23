// Copyright © 2026 GreyXI LLC. All rights reserved.

import SwiftUI

struct LogFile: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let size: Int64
    let modified: Date

    var name: String { url.lastPathComponent }

    static func all() -> [LogFile] {
        let dir = SessionLogger.logsDirectory
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        return urls
            .filter { $0.pathExtension == "log" }
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return LogFile(url: url,
                               size: Int64(values?.fileSize ?? 0),
                               modified: values?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }
    }
}

struct LogsView: View {
    @AppStorage(SettingsKey.loggingEnabled) private var loggingEnabled = false
    @State private var files: [LogFile] = []
    @State private var search = ""
    @State private var confirmDeleteAll = false

    private var filtered: [LogFile] {
        search.isEmpty ? files : files.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section {
                Toggle(isOn: $loggingEnabled) {
                    Label("Log all sessions", systemImage: loggingEnabled ? "record.circle.fill" : "record.circle")
                }
                .tint(.red)
            } footer: {
                Text("Files are named CONNECTION-YYYY-MM-DD-HHMM.log, e.g. \(SessionLogger.fileName(connectionName: "Prod-Web01")). Find them in the Files app under On My iPhone › GreyLink › Logs.")
            }

            Section("\(files.count) log file\(files.count == 1 ? "" : "s")") {
                if filtered.isEmpty {
                    Text(files.isEmpty ? "No logs yet." : "No matches.")
                        .foregroundStyle(Theme.secondaryText)
                }
                ForEach(filtered) { file in
                    NavigationLink {
                        LogViewerView(file: file)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(file.name)
                                .font(.system(.subheadline, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(file.modified.formatted(date: .abbreviated, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))")
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .contextMenu {
                        ShareLink(item: file.url) { Label("Share", systemImage: "square.and.arrow.up") }
                        Button(role: .destructive) { delete(file) } label: { Label("Delete", systemImage: "trash") }
                    }
                    .swipeActions {
                        Button(role: .destructive) { delete(file) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search log names")
        .navigationTitle("Session Logs")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) { confirmDeleteAll = true } label: {
                    Label("Delete All", systemImage: "trash")
                }
                .disabled(files.isEmpty)
            }
        }
        .confirmationDialog("Delete all \(files.count) logs?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) {
                for f in files { try? FileManager.default.removeItem(at: f.url) }
                reload()
            }
        }
        .refreshable { reload() }
        .onAppear(perform: reload)
    }

    private func reload() { files = LogFile.all() }

    private func delete(_ file: LogFile) {
        try? FileManager.default.removeItem(at: file.url)
        reload()
    }
}

struct LogViewerView: View {
    let file: LogFile
    @State private var text = ""
    @State private var truncated = false
    private let maxBytes = 1_000_000

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 8) {
                if truncated {
                    Text("Showing the last 1 MB. Share the file to see all of it.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding()
        }
        .background(Color.black)
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: file.url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let url = file.url
        let limit = maxBytes
        let result: (String, Bool) = await Task.detached {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return ("Unable to open log.", false) }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            let start = size > UInt64(limit) ? size - UInt64(limit) : 0
            try? handle.seek(toOffset: start)
            let data = (try? handle.readToEnd()) ?? Data()
            return (String(decoding: data, as: UTF8.self), start > 0)
        }.value
        text = result.0
        truncated = result.1
    }
}
