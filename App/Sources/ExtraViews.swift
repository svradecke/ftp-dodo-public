import SwiftUI
import DodoCore
import DodoConnect

/// Suche über alle Unterordner – auf der gerade aktiven Seite, ab dem aktuellen Ordner.
struct SearchSheet: View {
    @ObservedObject var session: SessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var pattern = ""
    @State private var results: [FileItem] = []
    @State private var scanned = 0
    @State private var task: Task<Void, Never>?
    @State private var selection: String?
    @State private var limitReached = false
    @FocusState private var focused: Bool

    private static let limit = 2000
    private var side: PaneSide { session.activeSide == .remote && session.isConnected ? .remote : .local }
    private var root: String { side == .remote ? session.remotePath : session.localURL.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(side == .remote ? L("Auf dem Server suchen", "Search on the server") : L("Lokal suchen", "Search locally")).font(.title3.bold())
            Text(L("ab \(root), einschließlich aller Unterordner", "from \(root), including all subfolders"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            HStack {
                TextField(L("Name oder Muster, z. B. *.php oder bericht", "Name or pattern, e.g. *.php or report"), text: $pattern)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(start)
                if task != nil {
                    Button(L("Anhalten", "Stop")) { task?.cancel() }
                } else {
                    Button(L("Suchen", "Search"), action: start).keyboardShortcut(.defaultAction).disabled(pattern.isEmpty)
                }
            }
            List(results, selection: $selection) { item in
                HStack {
                    Image(systemName: item.isDirectory ? "folder" : "doc").foregroundStyle(.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1)
                        Text(RemotePath.parent(item.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer()
                    Text(item.isDirectory ? "" : Format.bytes(item.size)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .tag(item.path)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { show(item) }
            }
            .listStyle(.inset)
            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                Text(status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Schließen", "Close")) { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("In der Liste zeigen", "Show in list")) {
                    if let item = results.first(where: { $0.path == selection }) { show(item) }
                }
                .disabled(selection == nil)
            }
        }
        .padding(16)
        .frame(width: 640, height: 480)
        .onAppear { focused = true }
        .onDisappear { task?.cancel() }
    }

    private var status: String {
        if limitReached { return L("Mehr als \(Self.limit) Treffer – bitte genauer suchen.", "More than \(Self.limit) matches – please narrow the search.") }
        return L("\(results.count) Treffer, \(scanned) Einträge durchsucht", "\(results.count) matches, \(scanned) entries scanned")
    }

    private func show(_ item: FileItem) {
        task?.cancel()
        session.reveal(item, side: side)
        dismiss()
    }

    private func start() {
        task?.cancel()
        results = []; scanned = 0; limitReached = false; selection = nil
        let pattern = self.pattern, root = self.root, side = self.side
        let fs = session.fs
        task = Task {
            defer { task = nil }
            if side == .remote, let fs {
                // Ordner für Ordner, damit Treffer sofort erscheinen und sich die Suche anhalten lässt.
                var pending = [root]
                while let directory = pending.popLast(), !Task.isCancelled, !limitReached {
                    guard let items = try? await fs.list(directory) else { continue } // z. B. keine Leseberechtigung
                    scanned += items.count
                    append(items.filter { Glob.matches($0.name, pattern: pattern) })
                    pending += items.filter { $0.isDirectory && !$0.isSymlink }.map(\.path)
                }
            } else {
                let found = AsyncStream<[FileItem]> { continuation in
                    let worker = Task.detached {
                        var batch: [FileItem] = []
                        if let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey]) {
                            for case let url as URL in enumerator {
                                if Task.isCancelled { break }
                                batch.append(LocalFileSystem.item(at: url))
                                if batch.count >= 200 { continuation.yield(batch); batch = [] }
                            }
                        }
                        continuation.yield(batch)
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in worker.cancel() }
                }
                for await batch in found {
                    if Task.isCancelled || limitReached { break }
                    scanned += batch.count
                    append(batch.filter { Glob.matches($0.name, pattern: pattern) })
                }
            }
        }
    }

    private func append(_ items: [FileItem]) {
        results += items.prefix(max(0, Self.limit - results.count))
        if results.count >= Self.limit { limitReached = true }
    }
}

/// Inhalt eines ZIP-Archivs als Liste (Ausgabe von `unzip -l`).
struct ZipSheet: View {
    let listing: SessionModel.ZipListing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Inhalt von „\(listing.name)“", "Contents of “\(listing.name)”")).font(.title3.bold())
            ScrollView([.vertical, .horizontal]) {
                Text(listing.text).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button(L("Schließen", "Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 620, height: 460)
    }
}

/// Hinweis im Fenster, wenn ein überwachter Abgleich Änderungen gefunden hat.
struct PendingSyncBanner: View {
    @ObservedObject var session: SessionModel
    @EnvironmentObject var app: AppState

    var body: some View {
        let profiles = app.syncProfiles.filter { $0.bookmarkID == session.bookmark?.id && app.pendingSync[$0.id] != nil }
        if session.isConnected, !profiles.isEmpty {
            VStack(spacing: 0) {
                ForEach(profiles) { profile in
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                        Text(L("\(app.pendingSync[profile.id] ?? 0) Änderung(en) zwischen \((profile.localPath as NSString).lastPathComponent) und \(profile.remotePath)",
                               "\(app.pendingSync[profile.id] ?? 0) change(s) between \((profile.localPath as NSString).lastPathComponent) and \(profile.remotePath)"))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(L("Vorschau …", "Preview…")) { session.openSync(profile) }
                        Button { app.pendingSync[profile.id] = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L("Hinweis ausblenden", "Dismiss"))
                    }
                    .font(.callout)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                Divider()
            }
            .background(.orange.opacity(0.12))
        }
    }
}
