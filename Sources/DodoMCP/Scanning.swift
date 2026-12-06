import Foundation
import DodoCore
import DodoConnect
import DodoSync

/// Obergrenzen je Aufruf. Sie verhindern, dass eine falsch verstandene Anweisung große Mengen bewegt.
public struct McpLimits: Sendable {
    /// Dateien je Übertragung.
    public var files = 500
    /// Bytes je Übertragung insgesamt.
    public var bytes: Int64 = 1_000_000_000
    /// Einträge beim Durchsuchen eines Ordnerbaums.
    public var entries = 20_000
    /// Ordner bei der Suche.
    public var searchDirectories = 1_000
    /// Größte Textdatei beim Lesen und Schreiben.
    public var textBytes: Int64 = 1_000_000
    /// Wie lange eine Abgleich-Vorschau gültig bleibt.
    public var planLifetime: TimeInterval = 600

    public init() {}
}

/// Ein Eintrag unterhalb eines Ordners.
struct ScannedEntry {
    let relative: String
    let item: FileItem
    /// Ein Ordner (keine Verknüpfung).
    var isDirectory: Bool { item.isDirectory && !item.isSymlink }
}

/// Durchläuft Ordnerbäume mit Obergrenze. Verknüpfungen, Teil-Dateien und – wenn nicht freigegeben – Verstecktes
/// bleiben außen vor.
enum Scanner {
    static func skips(_ name: String, allowHidden: Bool) -> Bool {
        (!allowHidden && PathRules.isHidden(name)) || name == ".DS_Store" || PathRules.isPartFile(name)
    }

    static func tooMany(_ limit: Int) -> McpError {
        McpError(L("Der Ordner enthält mehr als \(limit) Einträge. Bitte einen Unterordner wählen.",
                   "The folder holds more than \(limit) entries. Please choose a subfolder."))
    }

    static func remote(_ guardian: RemoteGuard, root: String, limit: Int) async throws -> [ScannedEntry] {
        var result: [ScannedEntry] = []
        var pending: [(path: String, relative: String)] = [(root, "")]
        while let next = pending.popLast() {
            try Task.checkCancellation()
            for item in try await guardian.list(next.path) {
                guard PathRules.isPlainName(item.name), !item.isSymlink,
                      !skips(item.name, allowHidden: guardian.allowHidden) else { continue }
                var entry = item
                entry.path = RemotePath.join(next.path, item.name)
                let relative = next.relative.isEmpty ? item.name : next.relative + "/" + item.name
                result.append(ScannedEntry(relative: relative, item: entry))
                if result.count > limit { throw tooMany(limit) }
                if item.isDirectory { pending.append((entry.path, relative)) }
            }
        }
        return result
    }

    static func local(_ root: URL, allowHidden: Bool, limit: Int) throws -> [ScannedEntry] {
        var result: [ScannedEntry] = []
        var pending: [(url: URL, relative: String)] = [(root, "")]
        while let next = pending.popLast() {
            try Task.checkCancellation()
            for name in try FileManager.default.contentsOfDirectory(atPath: next.url.path).sorted() {
                guard PathRules.isPlainName(name), !skips(name, allowHidden: allowHidden) else { continue }
                let url = next.url.appendingPathComponent(name)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                let type = info.st_mode & S_IFMT
                // Verknüpfungen und Sonderdateien nie anfassen.
                guard type == S_IFDIR || type == S_IFREG else { continue }
                let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
                let item = FileItem(name: name, path: url.path, isDirectory: type == S_IFDIR,
                                    size: type == S_IFDIR ? 0 : Int64(info.st_size), modified: modified)
                let relative = next.relative.isEmpty ? name : next.relative + "/" + name
                result.append(ScannedEntry(relative: relative, item: item))
                if result.count > limit { throw tooMany(limit) }
                if type == S_IFDIR { pending.append((url, relative)) }
            }
        }
        return result
    }

    static func syncEntries(_ entries: [ScannedEntry]) -> [SyncEntry] {
        entries.map { SyncEntry(relativePath: $0.relative, size: $0.isDirectory ? 0 : $0.item.size,
                                modified: $0.item.modified, isDirectory: $0.isDirectory) }
    }
}
