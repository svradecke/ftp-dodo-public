import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DodoCore

/// Ein Eintrag im Kontextmenü der Dateiliste.
enum MenuEntry {
    case action(String, symbol: String, enabled: Bool = true, () -> Void)
    case separator
}

private final class ClosureMenuItem: NSMenuItem {
    private var handler: (() -> Void)?
    convenience init(title: String, symbol: String, enabled: Bool, handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: "")
        self.handler = handler
        target = self
        isEnabled = enabled
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    @objc private func run() { handler?() }
}

/// NSTableView mit Kontextmenü, Tastatursteuerung und Fokusmeldung.
final class DodoTableView: NSTableView {
    var menuProvider: (() -> [MenuEntry])?
    var keyHandler: ((NSEvent) -> Bool)?
    var focusHandler: (() -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 {
            if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        } else {
            deselectAll(nil)
        }
        window?.makeFirstResponder(self)
        guard let entries = menuProvider?(), !entries.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator: menu.addItem(.separator())
            case let .action(title, symbol, enabled, handler):
                menu.addItem(ClosureMenuItem(title: title, symbol: symbol, enabled: enabled, handler: handler))
            }
        }
        return menu
    }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        focusHandler?()
        return super.becomeFirstResponder()
    }
}

/// Dateiliste auf AppKit-Basis. Entscheidung: NSTableView statt SwiftUI-`Table`, weil sie bei zehntausenden Einträgen
/// flüssig bleibt und Drag & Drop (Finder ↔ App ↔ Server) sowie Tastaturbedienung vollständig beherrscht.
struct FileTable: NSViewRepresentable {
    static let remoteType = NSPasteboard.PasteboardType("de.vanradecke.ftp-dodo.remote-item")

    let items: [FileItem]
    @Binding var selection: Set<String>
    let side: PaneSide
    let sessionID: UUID
    let label: String
    var onOpen: (FileItem) -> Void
    var onFocus: () -> Void
    var onRename: (FileItem) -> Void
    var onPreview: (FileItem) -> Void
    var onGoUp: () -> Void
    var menu: () -> [MenuEntry]
    /// Lokale Dateien wurden hier abgelegt (Ziel: Ordner-Zeile oder `nil` für den aktuellen Ordner).
    var onDropFiles: ([URL], FileItem?) -> Void
    /// Remote-Einträge derselben Sitzung wurden hier abgelegt.
    var onDropRemote: ([String], FileItem?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = DodoTableView()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = max(22, NSFont.preferredFont(forTextStyle: .body).boundingRectForFont.height + 6)
        table.setAccessibilityLabel(label)

        let columns: [(String, String, CGFloat, CGFloat)] = [
            ("name", L("Name", "Name"), 260, 120), ("size", L("Größe", "Size"), 80, 60),
            ("modified", L("Geändert", "Modified"), 150, 100), ("permissions", L("Rechte", "Permissions"), 90, 70),
        ]
        for (id, title, width, minWidth) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = minWidth
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            table.addTableColumn(column)
        }
        // Spaltenbreiten und -reihenfolge je Seite merken (nach dem Anlegen der Spalten setzen).
        table.autosaveName = "fileTable.\(side == .local ? "local" : "remote")"
        table.autosaveTableColumns = true
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClick)
        table.registerForDraggedTypes([.fileURL, Self.remoteType])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        context.coordinator.table = table

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let table = coordinator.table else { return }
        table.menuProvider = menu
        table.focusHandler = onFocus
        table.keyHandler = { [weak coordinator] event in coordinator?.handleKey(event) ?? false }
        if coordinator.source != items { coordinator.setItems(items) }
        coordinator.applySelection(selection)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: FileTable
        weak var table: DodoTableView?
        private(set) var source: [FileItem] = []
        private var rows: [FileItem] = []
        private var syncingSelection = false

        init(_ parent: FileTable) { self.parent = parent }

        func setItems(_ items: [FileItem]) {
            source = items
            sortRows()
        }

        private func sortRows() {
            let descriptor = table?.sortDescriptors.first
            let ascending = descriptor?.ascending ?? true
            let key = descriptor?.key ?? "name"
            rows = source.sorted { a, b in
                // Ordner stehen immer vor Dateien – unabhängig von der Sortierspalte.
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                let byName = a.name.localizedStandardCompare(b.name) == .orderedAscending
                let result: Bool
                switch key {
                case "size" where a.size != b.size: result = a.size < b.size
                case "modified" where a.modified != b.modified:
                    result = (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
                case "permissions" where a.permissions != b.permissions: result = (a.permissions ?? 0) < (b.permissions ?? 0)
                case "name": result = byName
                default: return byName // Gleichstand in der Sortierspalte: stabil nach Name
                }
                return ascending ? result : !result
            }
            syncingSelection = true
            table?.reloadData()
            syncingSelection = false
            applySelection(parent.selection, force: true)
        }

        func applySelection(_ selection: Set<String>, force: Bool = false) {
            guard let table else { return }
            let wanted = IndexSet(rows.indices.filter { selection.contains(rows[$0].id) })
            guard force || wanted != table.selectedRowIndexes else { return }
            syncingSelection = true
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            syncingSelection = false
        }

        // MARK: Daten

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { sortRows() }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let column = tableColumn, row < rows.count else { return nil }
            let item = rows[row]
            let id = column.identifier
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
            let font = NSFont.preferredFont(forTextStyle: .body)
            cell.textField?.font = id.rawValue == "permissions" ? .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular) : font
            switch id.rawValue {
            case "name":
                cell.textField?.stringValue = item.name
                cell.imageView?.image = icon(for: item)
                cell.textField?.textColor = item.isHidden ? .secondaryLabelColor : .labelColor
            case "size":
                cell.textField?.stringValue = item.isDirectory ? "–" : Format.bytes(item.size)
                cell.textField?.textColor = .secondaryLabelColor
            case "modified":
                cell.textField?.stringValue = item.modified.map { shortDateFormatter.string(from: $0) } ?? "–"
                cell.textField?.textColor = .secondaryLabelColor
            default:
                cell.textField?.stringValue = item.permissions.map { Permissions.symbolic($0) } ?? "–"
                cell.textField?.textColor = .secondaryLabelColor
            }
            return cell
        }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            if id.rawValue == "name" {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
                    text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                ])
            } else {
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
                if id.rawValue == "size" { text.alignment = .right }
            }
            NSLayoutConstraint.activate([
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private func icon(for item: FileItem) -> NSImage {
            if parent.side == .local { return NSWorkspace.shared.icon(forFile: item.path) }
            if item.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
            return NSWorkspace.shared.icon(for: UTType(filenameExtension: RemotePath.fileExtension(item.path)) ?? .data)
        }

        // MARK: Auswahl und Tastatur

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncingSelection, let table else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil })
            if ids != parent.selection { parent.selection = ids }
            // Wer hier auswählt, arbeitet auf dieser Seite – auch wenn die Auswahl nicht per Mausklick entstand
            // (VoiceOver, Tastatur, Bedienungshilfen).
            if !ids.isEmpty { parent.onFocus() }
        }

        private var selectedItems: [FileItem] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil }
        }

        @objc func doubleClick() {
            guard let table, table.clickedRow >= 0, table.clickedRow < rows.count else { return }
            parent.onOpen(rows[table.clickedRow])
        }

        func handleKey(_ event: NSEvent) -> Bool {
            let command = event.modifierFlags.contains(.command)
            switch event.keyCode {
            case 36, 76: // Return/Enter: wie im Finder umbenennen
                guard selectedItems.count == 1 else { return false }
                parent.onRename(selectedItems[0])
                return true
            case 49: // Leertaste: Vorschau
                guard let item = selectedItems.first else { return false }
                parent.onPreview(item)
                return true
            case 125 where command: // ⌘↓ öffnen
                guard let item = selectedItems.first else { return false }
                parent.onOpen(item)
                return true
            case 126 where command: // ⌘↑ übergeordneter Ordner
                parent.onGoUp()
                return true
            default: return false
            }
        }

        // MARK: Drag & Drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard row < rows.count else { return nil }
            if parent.side == .local { return URL(fileURLWithPath: rows[row].path) as NSURL }
            let item = NSPasteboardItem()
            item.setString("\(parent.sessionID.uuidString)\n\(rows[row].path)", forType: FileTable.remoteType)
            return item
        }

        private func remotePaths(_ info: NSDraggingInfo) -> [String] {
            (info.draggingPasteboard.pasteboardItems ?? []).compactMap { item in
                guard let value = item.string(forType: FileTable.remoteType) else { return nil }
                let parts = value.split(separator: "\n", maxSplits: 1).map(String.init)
                return parts.count == 2 && parts[0] == parent.sessionID.uuidString ? parts[1] : nil
            }
        }

        private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
            (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            let remote = remotePaths(info), files = fileURLs(info)
            guard !remote.isEmpty || !files.isEmpty else { return [] }
            let onFolder = dropOperation == .on && row >= 0 && row < rows.count && rows[row].isDirectory
            if onFolder {
                let target = rows[row]
                if remote.contains(target.path) || files.contains(where: { $0.path == target.path }) { return [] }
            } else {
                tableView.setDropRow(-1, dropOperation: .on) // ganzer Bereich = aktueller Ordner
            }
            let sameSide = (parent.side == .remote) == !remote.isEmpty
            if sameSide {
                // Innerhalb derselben Seite: nur Verschieben in einen Unterordner ist sinnvoll.
                let fromOwnTable = (info.draggingSource as? NSTableView) === tableView
                if !onFolder && (fromOwnTable || parent.side == .remote) { return [] }
                return fromOwnTable || parent.side == .remote ? .move : .copy
            }
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            let target = row >= 0 && row < rows.count && rows[row].isDirectory ? rows[row] : nil
            let remote = remotePaths(info)
            if !remote.isEmpty {
                parent.onDropRemote(remote, target)
                return true
            }
            let files = fileURLs(info)
            guard !files.isEmpty else { return false }
            parent.onDropFiles(files, target)
            return true
        }
    }
}
