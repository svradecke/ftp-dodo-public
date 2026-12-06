import Foundation
import DodoCore
import DodoConnect
import DodoTransfer

/// Liest beide Seiten ein und führt einen bestätigten Plan aus.
public enum SyncRunner {
    public static func scanLocal(_ root: URL) -> [SyncEntry] {
        let tree = LocalFileSystem.walk(root)
        return tree.files.map { SyncEntry(relativePath: $0.relativePath, size: $0.item.size, modified: $0.item.modified) }
            + tree.directories.map { SyncEntry(relativePath: $0, isDirectory: true) }
    }

    public static func scanRemote(_ fs: RemoteFileSystem, root: String) async throws -> [SyncEntry] {
        try await fs.walk(root).compactMap { item in
            // Ein Eintrag, der sich nicht zuordnen lässt, darf nicht fehlen: Beim Spiegeln sähe es aus, als gäbe
            // es ihn auf dem Server nicht, und die lokale Datei würde zum Löschen vorgeschlagen.
            guard let relative = RemotePath.relativeListed(item.path, to: root) else {
                throw DodoError.generic(L("Der Server nennt „\(item.path)“ außerhalb von „\(root)“.",
                                          "The server lists “\(item.path)” outside of “\(root)”."))
            }
            guard !relative.isEmpty else { return nil }
            let isDirectory = item.isDirectory && !item.isSymlink
            return SyncEntry(relativePath: relative, size: isDirectory ? 0 : item.size, modified: item.modified, isDirectory: isDirectory)
        }
    }

    /// Vergleich beider Seiten als Vorschau. Verändert nichts.
    public static func preview(fs: RemoteFileSystem, localRoot: URL, remoteRoot: String, options: SyncOptions) async throws -> [SyncAction] {
        try await previewDetailed(fs: fs, localRoot: localRoot, remoteRoot: remoteRoot, options: options).actions
    }

    /// Wie `preview`, dazu das Ziel (für den Löschanteil) und ob das Löschen wegen einer leeren Quelle entfällt.
    public struct Preview: Sendable {
        public var actions: [SyncAction]
        /// Einträge der Zielseite (ohne ausgeschlossene), nur beim Spiegeln.
        public var destination: [SyncEntry]
        public var deletionBlockedByEmptySource: Bool
    }

    public static func previewDetailed(fs: RemoteFileSystem, localRoot: URL, remoteRoot: String, options: SyncOptions) async throws -> Preview {
        let remote = try await scanRemote(fs, root: remoteRoot)
        let local = scanLocal(localRoot)
        var options = options
        if !fs.preservesModificationDates { options.datesComparable = false }
        let blocked = SyncPlanner.deletionBlockedBecauseSourceIsEmpty(local: local, remote: remote, options: options)
        let destination = (options.mode == .upload ? remote : local).filter { !options.excludes($0.relativePath) }
        return Preview(actions: SyncPlanner.plan(local: local, remote: remote, options: options),
                       destination: destination, deletionBlockedByEmptySource: blocked)
    }

    public struct Summary: Sendable, Equatable {
        public var transfers = 0
        public var deletions = 0
        public var renames = 0
        public var skipped = 0
    }

    /// Führt die Aktionen aus: Umbenennen und Löschen sofort, Übertragungen über die Warteschlange.
    @discardableResult
    public static func execute(_ actions: [SyncAction], fs: RemoteFileSystem, localRoot: URL, remoteRoot: String,
                               bookmarkID: UUID, engine: TransferEngine, log: ActivityLog? = nil) async throws -> Summary {
        var summary = Summary()
        var localNames = Set(scanLocal(localRoot).map(\.relativePath))
        var remoteNames = Set(try await scanRemote(fs, root: remoteRoot).map(\.relativePath))
        var records: [TransferRecord] = []
        let fm = FileManager.default

        for action in actions {
            let steps = SyncPlanner.steps(for: action, existingLocal: localNames, existingRemote: remoteNames)
            if steps.isEmpty { summary.skipped += 1; continue }
            for step in steps {
                switch step {
                case let .upload(path, name):
                    let source = localRoot.appendingPathComponent(path)
                    let target = RemotePath.join(remoteRoot, name)
                    if action.local?.isDirectory == true {
                        try await fs.createDirectories(target)
                    } else {
                        let size = (try? fm.attributesOfItem(atPath: source.path))?[.size] as? NSNumber
                        records.append(TransferRecord(bookmarkID: bookmarkID, direction: .upload, localPath: source.path,
                                                      remotePath: target, totalBytes: size?.int64Value ?? 0))
                        summary.transfers += 1
                    }
                    remoteNames.insert(name)
                case let .download(path, name):
                    let target = localRoot.appendingPathComponent(name)
                    if action.remote?.isDirectory == true {
                        try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    } else {
                        records.append(TransferRecord(bookmarkID: bookmarkID, direction: .download, localPath: target.path,
                                                      remotePath: RemotePath.join(remoteRoot, path),
                                                      totalBytes: action.remote?.size ?? 0))
                        summary.transfers += 1
                    }
                    localNames.insert(name)
                case let .renameLocal(from, to):
                    try fm.moveItem(at: localRoot.appendingPathComponent(from), to: localRoot.appendingPathComponent(to))
                    localNames.insert(to)
                    summary.renames += 1
                case let .renameRemote(from, to):
                    try await fs.rename(from: RemotePath.join(remoteRoot, from), to: RemotePath.join(remoteRoot, to))
                    remoteNames.insert(to)
                    summary.renames += 1
                case let .deleteLocal(path, _):
                    // In den Papierkorb statt endgültig löschen – eine Synchronisation soll rückholbar bleiben.
                    try fm.trashItem(at: localRoot.appendingPathComponent(path), resultingItemURL: nil)
                    log?.log(L("In den Papierkorb gelegt: \(path)", "Moved to Trash: \(path)"))
                    summary.deletions += 1
                case let .deleteRemote(path, isDirectory):
                    let full = RemotePath.join(remoteRoot, path)
                    try await fs.removeRecursively(FileItem(name: RemotePath.lastComponent(full), path: full, isDirectory: isDirectory))
                    log?.log(L("Auf dem Server gelöscht: \(full)", "Deleted on server: \(full)"))
                    summary.deletions += 1
                }
            }
        }
        await engine.enqueue(records)
        return summary
    }
}
