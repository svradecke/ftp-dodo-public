import SwiftUI
import DodoCore

/// Kopfzeile einer Fensterhälfte: Navigation, Pfad, Filter.
struct PaneHeader: View {
    let title: String
    let symbol: String
    let path: String
    @Binding var filter: String
    let focusToken: Int
    let isActive: Bool
    var onUp: () -> Void
    var onReload: () -> Void
    var onSubmitPath: (String) -> Void

    @State private var pathText = ""
    @FocusState private var filterFocused: Bool

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.headline)
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                Spacer()
                TextField(L("Filter, z. B. *.html", "Filter, e.g. *.html"), text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 170)
                    .focused($filterFocused)
                    .accessibilityLabel(L("Filter \(title)", "Filter \(title)"))
            }
            HStack(spacing: 6) {
                Button(action: onUp) { Image(systemName: "chevron.up") }
                    .help(L("Übergeordneter Ordner (⌘↑)", "Enclosing folder (⌘↑)"))
                    .accessibilityLabel(L("Übergeordneter Ordner", "Enclosing folder"))
                TextField(L("Pfad", "Path"), text: $pathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .onSubmit { onSubmitPath(pathText) }
                    .accessibilityLabel(L("Pfad \(title)", "Path \(title)"))
                Button(action: onReload) { Image(systemName: "arrow.clockwise") }
                    .help(L("Aktualisieren (⌘R)", "Reload (⌘R)"))
                    .accessibilityLabel(L("Aktualisieren", "Reload"))
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .onAppear { pathText = path }
        .onChange(of: path) { _, new in pathText = new }
        .onChange(of: focusToken) { _, _ in if isActive { filterFocused = true } }
    }
}

struct PaneFooter: View {
    let total: Int
    let visible: Int
    let selected: [FileItem]

    var body: some View {
        HStack {
            Text(visible == total ? L("\(total) Objekte", "\(total) items") : L("\(visible) von \(total) Objekten", "\(visible) of \(total) items"))
            if !selected.isEmpty {
                Text("·")
                Text(L("\(selected.count) ausgewählt, \(Format.bytes(selected.filter { !$0.isDirectory }.map(\.size).reduce(0, +)))",
                       "\(selected.count) selected, \(Format.bytes(selected.filter { !$0.isDirectory }.map(\.size).reduce(0, +)))"))
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

struct LocalPane: View {
    @ObservedObject var session: SessionModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: L("Lokal", "Local"), symbol: "laptopcomputer", path: session.localURL.path, filter: $session.localFilter,
                       focusToken: session.focusFilterToken, isActive: session.activeSide == .local,
                       onUp: { session.goUp(.local) }, onReload: { session.loadLocal() },
                       onSubmitPath: { session.navigateLocal(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)) })
            Divider()
            FileTable(items: session.visibleLocal, selection: $session.localSelection, side: .local, sessionID: session.id,
                      label: L("Lokale Dateien", "Local files"),
                      onOpen: { session.open($0, side: .local) },
                      onFocus: { session.activeSide = .local },
                      onRename: { session.rename($0, side: .local) },
                      onPreview: { session.preview($0, side: .local) },
                      onGoUp: { session.goUp(.local) },
                      menu: menu,
                      onDropFiles: { urls, target in
                          if let target { session.moveLocal(urls, into: URL(fileURLWithPath: target.path)) }
                      },
                      onDropRemote: { paths, target in
                          let items = session.remoteItems.filter { paths.contains($0.path) }
                          session.download(items, to: target.map { URL(fileURLWithPath: $0.path) })
                      })
            Divider()
            PaneFooter(total: session.localItems.count, visible: session.visibleLocal.count, selected: session.selectedLocal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func menu() -> [MenuEntry] {
        let items = session.selectedLocal
        var entries: [MenuEntry] = []
        if !items.isEmpty {
            entries.append(.action(L("Hochladen", "Upload"), symbol: "arrow.up.circle", enabled: session.isConnected) { session.uploadSelection() })
            if items.count == 1 {
                entries.append(.action(L("Öffnen", "Open"), symbol: "arrow.up.forward.app") { session.open(items[0], side: .local) })
                entries.append(.action(L("Vorschau", "Quick Look"), symbol: "eye", enabled: !items[0].isDirectory) { session.preview(items[0], side: .local) })
                entries.append(.action(L("Umbenennen …", "Rename…"), symbol: "pencil") { session.rename(items[0], side: .local) })
            }
            entries.append(.action(L("Duplizieren", "Duplicate"), symbol: "plus.square.on.square") { session.duplicate(items, side: .local) })
            entries.append(.action(L("Als ZIP komprimieren", "Compress as ZIP"), symbol: "doc.zipper") { session.compress(items) })
            if items.count == 1, RemotePath.fileExtension(items[0].path) == "zip" {
                entries.append(.action(L("ZIP-Inhalt ansehen", "View ZIP contents"), symbol: "list.bullet.rectangle") { session.showZipContents(items[0], side: .local) })
                entries.append(.action(L("ZIP entpacken", "Extract ZIP"), symbol: "shippingbox") { session.extract(items[0]) })
            }
            entries.append(.action(L("Im Finder zeigen", "Show in Finder"), symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(items.map { URL(fileURLWithPath: $0.path) })
            })
            entries.append(.separator)
            entries.append(.action(L("In den Papierkorb legen", "Move to Trash"), symbol: "trash") { session.delete(items, side: .local) })
            entries.append(.separator)
        }
        entries.append(.action(L("Neuer Ordner …", "New Folder…"), symbol: "folder.badge.plus") { session.newFolder(.local) })
        entries.append(.action(L("Aktualisieren", "Reload"), symbol: "arrow.clockwise") { session.loadLocal() })
        return entries
    }
}

struct RemotePane: View {
    @ObservedObject var session: SessionModel
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 0) {
            switch session.status {
            case .connected:
                PaneHeader(title: session.bookmark?.displayName ?? L("Server", "Server"), symbol: session.bookmark?.symbol ?? "server.rack",
                           path: session.remotePath, filter: $session.remoteFilter, focusToken: session.focusFilterToken,
                           isActive: session.activeSide == .remote,
                           onUp: { session.goUp(.remote) }, onReload: { Task { await session.loadRemote() } },
                           onSubmitPath: { session.navigateRemote($0) })
                Divider()
                FileTable(items: session.visibleRemote, selection: $session.remoteSelection, side: .remote, sessionID: session.id,
                          label: L("Dateien auf dem Server", "Files on the server"),
                          onOpen: { session.open($0, side: .remote) },
                          onFocus: { session.activeSide = .remote },
                          onRename: { session.rename($0, side: .remote) },
                          onPreview: { session.preview($0, side: .remote) },
                          onGoUp: { session.goUp(.remote) },
                          menu: menu,
                          onDropFiles: { urls, target in session.upload(urls, to: target?.path) },
                          onDropRemote: { paths, target in
                              if let target { session.moveRemote(paths, into: target.path) }
                          })
                .overlay { if session.remoteLoading { ProgressView().controlSize(.small) } }
                Divider()
                PaneFooter(total: session.remoteItems.count, visible: session.visibleRemote.count, selected: session.selectedRemote)
            case .connecting:
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L("Verbinde mit \(session.bookmark?.host ?? "") …", "Connecting to \(session.bookmark?.host ?? "") …"))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label(L("Verbindung fehlgeschlagen", "Connection failed"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    if let bookmark = session.bookmark {
                        Button(L("Erneut versuchen", "Try again")) { session.connect(bookmark) }
                        Button(L("Bookmark bearbeiten …", "Edit bookmark…")) { session.editingBookmark = bookmark }
                    }
                }
            case .disconnected:
                ContentUnavailableView {
                    Label(L("Nicht verbunden", "Not connected"), systemImage: "bolt.horizontal.circle")
                } description: {
                    Text(L("Wähle links ein Bookmark oder verbinde dich schnell mit ⌘K.", "Pick a bookmark on the left or connect quickly with ⌘K."))
                } actions: {
                    Button(L("Schnell verbinden …", "Quick Connect…")) { session.showQuickConnect = true }
                        .keyboardShortcut(.defaultAction)
                    Button(L("Neues Bookmark …", "New Bookmark…")) { session.editingBookmark = Bookmark() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func menu() -> [MenuEntry] {
        let items = session.selectedRemote
        var entries: [MenuEntry] = []
        if !items.isEmpty {
            entries.append(.action(L("Herunterladen", "Download"), symbol: "arrow.down.circle") { session.downloadSelection() })
            if items.count == 1 {
                let item = items[0]
                entries.append(.action(item.isDirectory ? L("Öffnen", "Open") : L("Im Editor bearbeiten", "Edit in editor"),
                                       symbol: "square.and.pencil") { session.open(item, side: .remote) })
                entries.append(.action(L("Vorschau", "Quick Look"), symbol: "eye", enabled: !item.isDirectory) { session.preview(item, side: .remote) })
                entries.append(.action(L("Umbenennen …", "Rename…"), symbol: "pencil") { session.rename(item, side: .remote) })
                entries.append(.action(L("Berechtigungen …", "Permissions…"), symbol: "lock.shield") { session.permissionsTarget = item })
                if RemotePath.fileExtension(item.path) == "zip" {
                    entries.append(.action(L("ZIP-Inhalt ansehen", "View ZIP contents"), symbol: "list.bullet.rectangle") { session.showZipContents(item, side: .remote) })
                }
            }
            entries.append(.action(L("Duplizieren", "Duplicate"), symbol: "plus.square.on.square",
                                   enabled: !items.contains { $0.isDirectory }) { session.duplicate(items, side: .remote) })
            entries.append(.action(L("Pfad kopieren", "Copy path"), symbol: "doc.on.clipboard") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(items.map(\.path).joined(separator: "\n"), forType: .string)
            })
            entries.append(.separator)
            entries.append(.action(L("Löschen …", "Delete…"), symbol: "trash") { session.delete(items, side: .remote) })
            entries.append(.separator)
        }
        entries.append(.action(L("Neuer Ordner …", "New Folder…"), symbol: "folder.badge.plus") { session.newFolder(.remote) })
        entries.append(.action(L("Aktualisieren", "Reload"), symbol: "arrow.clockwise") { Task { await session.loadRemote() } })
        return entries
    }
}

/// Berechtigungen als Kästchen und Oktalzahl – beide Darstellungen bleiben synchron.
struct PermissionsSheet: View {
    let item: FileItem
    var onSave: (UInt16) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: UInt16
    @State private var octal: String

    init(item: FileItem, onSave: @escaping (UInt16) -> Void) {
        self.item = item
        self.onSave = onSave
        let initial = (item.permissions ?? 0o644) & 0o777
        _mode = State(initialValue: initial)
        _octal = State(initialValue: Permissions.octal(initial))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Berechtigungen für „\(item.name)“", "Permissions for “\(item.name)”")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    Text(L("Lesen", "Read")); Text(L("Schreiben", "Write")); Text(L("Ausführen", "Execute"))
                }
                .font(.caption).foregroundStyle(.secondary)
                row(L("Besitzer", "Owner"), shift: 6)
                row(L("Gruppe", "Group"), shift: 3)
                row(L("Andere", "Others"), shift: 0)
            }
            HStack {
                Text(L("Oktal:", "Octal:"))
                TextField("755", text: $octal)
                    .frame(width: 70)
                    .font(.body.monospaced())
                    .onChange(of: octal) { _, new in if let parsed = Permissions.parseOctal(new) { mode = parsed & 0o777 } }
                Text(Permissions.symbolic(mode)).font(.body.monospaced()).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(L("Abbrechen", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Anwenden", "Apply")) { onSave(mode); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func row(_ title: String, shift: UInt16) -> some View {
        GridRow {
            Text(title)
            ForEach([UInt16(4), 2, 1], id: \.self) { bit in
                Toggle("", isOn: Binding(
                    get: { mode & (bit << shift) != 0 },
                    set: { on in
                        if on { mode |= bit << shift } else { mode &= ~(bit << shift) }
                        octal = Permissions.octal(mode)
                    }))
                .labelsHidden()
                .accessibilityLabel("\(title) \(bit == 4 ? L("Lesen", "read") : bit == 2 ? L("Schreiben", "write") : L("Ausführen", "execute"))")
            }
        }
    }
}
