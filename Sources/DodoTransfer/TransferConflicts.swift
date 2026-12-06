import Foundation
import DodoCore
import DodoConnect

/// Eine geplante Übertragung, deren Ziel schon vorhanden ist.
public struct TransferConflict: Identifiable, Hashable, Sendable {
    public let record: TransferRecord
    public let sourceSize: Int64
    public let sourceModified: Date?
    public let targetSize: Int64
    public let targetModified: Date?

    public var id: UUID { record.id }

    public init(record: TransferRecord, sourceSize: Int64, sourceModified: Date?, targetSize: Int64, targetModified: Date?) {
        self.record = record
        self.sourceSize = sourceSize; self.sourceModified = sourceModified
        self.targetSize = targetSize; self.targetModified = targetModified
    }

    /// Pfad der vorhandenen Datei am Ziel.
    public var targetPath: String { record.direction == .upload ? record.remotePath : record.localPath }

    /// Gleiche Größe und gleiches Änderungsdatum (auf zwei Sekunden genau – manche Server runden).
    public var isIdentical: Bool {
        guard sourceSize == targetSize, let sourceModified, let targetModified else { return false }
        return abs(sourceModified.timeIntervalSince(targetModified)) <= 2
    }

    /// Die Quelle ist nachweislich neuer als das Ziel. Fehlt ein Datum, gilt sie nicht als neuer.
    public var sourceIsNewer: Bool {
        guard let sourceModified, let targetModified else { return false }
        return sourceModified.timeIntervalSince(targetModified) > 2
    }
}

/// Was mit einer Übertragung geschieht, deren Ziel schon vorhanden ist.
public enum ConflictChoice: String, CaseIterable, Sendable, Identifiable {
    case replace, skip, keepBoth

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .replace: L("Ersetzen", "Replace")
        case .skip: L("Überspringen", "Skip")
        case .keepBoth: L("Beide behalten", "Keep both")
        }
    }
}

/// Findet vorhandene Zieldateien, bevor etwas in die Warteschlange kommt, und wendet die Entscheidung an.
public enum TransferConflicts {
    /// Fortschritt der Prüfung: erledigte und insgesamt abzufragende Server-Ordner.
    public typealias Progress = @Sendable (_ done: Int, _ total: Int) async -> Void

    /// Übertragungen aus `records`, deren Ziel schon als Datei vorhanden ist.
    ///
    /// Auf dem Server wird nie je Datei gefragt, sondern je Ordner einmal aufgelistet, mehrere Ordner zugleich.
    /// Uploads: Ordner, die es laut der Auflistung ihres Elternordners noch nicht gibt, werden gar nicht abgefragt.
    /// Downloads: zuerst lokal prüfen (kostet nichts), dann nur die Server-Ordner der Treffer auflisten.
    /// Wird die Aufgabe abgebrochen, endet die Prüfung vorzeitig; der Aufrufer prüft `Task.isCancelled`.
    public static func find(_ records: [TransferRecord], fs: RemoteFileSystem, progress: Progress? = nil) async -> [TransferConflict] {
        let fm = FileManager.default
        let uploads = records.filter { $0.direction == .upload }
        // Downloads, deren lokales Ziel schon als Datei vorhanden ist.
        let downloads = records.filter { record in
            guard record.direction == .download else { return false }
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: record.localPath, isDirectory: &isDirectory) && !isDirectory.boolValue
        }

        let uploadParents = Set(uploads.map { RemotePath.parent($0.remotePath) })
        let downloadParents = Set(downloads.map { RemotePath.parent($0.remotePath) })
        let total = uploadParents.union(downloadParents).count
        let counter = Counter()
        var listings: [String: [String: FileItem]] = [:]

        // Upload-Ziele von oben nach unten, damit fehlende Ordner ihre Unterordner gleich mit erledigen.
        let byDepth = Dictionary(grouping: uploadParents) { $0.split(separator: "/").count }
        for depth in byDepth.keys.sorted() {
            var toList: [String] = []
            for parent in byDepth[depth] ?? [] {
                let above = RemotePath.parent(parent)
                if above != parent, let known = listings[above], known[RemotePath.lastComponent(parent)]?.isDirectory != true {
                    listings[parent] = [:] // den Ordner gibt es noch nicht – nichts zu ersetzen
                    await progress?(await counter.next(), total)
                } else {
                    toList.append(parent)
                }
            }
            for (path, items) in await list(toList, fs: fs, counter: counter, total: total, progress: progress) { listings[path] = items }
            if Task.isCancelled { return [] }
        }
        let missing = downloadParents.filter { listings[$0] == nil }
        for (path, items) in await list(Array(missing), fs: fs, counter: counter, total: total, progress: progress) { listings[path] = items }
        if Task.isCancelled { return [] }

        var conflicts: [TransferConflict] = []
        let existing = Dictionary(downloads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for record in records {
            switch record.direction {
            case .upload:
                guard let target = listings[RemotePath.parent(record.remotePath)]?[RemotePath.lastComponent(record.remotePath)],
                      !target.isDirectory else { continue }
                let attributes = try? fm.attributesOfItem(atPath: record.localPath)
                conflicts.append(TransferConflict(
                    record: record,
                    sourceSize: (attributes?[.size] as? NSNumber)?.int64Value ?? record.totalBytes,
                    sourceModified: attributes?[.modificationDate] as? Date,
                    targetSize: target.size, targetModified: target.modified))
            case .download:
                guard existing[record.id] != nil else { continue }
                let attributes = try? fm.attributesOfItem(atPath: record.localPath)
                let source = listings[RemotePath.parent(record.remotePath)]?[RemotePath.lastComponent(record.remotePath)]
                conflicts.append(TransferConflict(
                    record: record,
                    sourceSize: source?.size ?? record.totalBytes, sourceModified: source?.modified,
                    targetSize: (attributes?[.size] as? NSNumber)?.int64Value ?? 0,
                    targetModified: attributes?[.modificationDate] as? Date))
            }
        }
        return conflicts
    }

    private actor Counter {
        private var value = 0
        func next() -> Int { value += 1; return value }
    }

    /// Listet mehrere Server-Ordner auf, höchstens vier zugleich. Ein Ordner, der sich nicht auflisten lässt
    /// (meist: es gibt ihn noch nicht), zählt als leer.
    private static func list(_ paths: [String], fs: RemoteFileSystem, counter: Counter, total: Int,
                             progress: Progress?) async -> [(String, [String: FileItem])] {
        guard !paths.isEmpty else { return [] }
        return await withTaskGroup(of: (String, [String: FileItem]).self) { group in
            var result: [(String, [String: FileItem])] = []
            var next = 0
            func add() {
                guard next < paths.count else { return }
                let path = paths[next]
                next += 1
                group.addTask {
                    let items = Task.isCancelled ? [] : ((try? await fs.list(path)) ?? [])
                    await progress?(await counter.next(), total)
                    return (path, Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }))
                }
            }
            for _ in 0..<min(4, paths.count) { add() }
            for await entry in group {
                result.append(entry)
                add()
            }
            return result
        }
    }

    /// Entscheidung je Konflikt nach der Regel des Bookmarks. `nil` heißt: Der Nutzer muss gefragt werden.
    /// Identische Dateien werden nie erneut übertragen – außer die Regel lautet „Immer ersetzen“.
    public static func choice(for conflict: TransferConflict, policy: ExistingFilePolicy) -> ConflictChoice? {
        switch policy {
        case .replace: .replace
        case .skip: .skip
        case .newer: conflict.sourceIsNewer ? .replace : .skip
        case .ask: conflict.isIdentical ? .skip : nil
        }
    }

    /// Wendet die Entscheidungen an: Übersprungenes fällt weg, „Beide behalten“ bekommt einen freien Namen.
    /// Konflikte ohne Eintrag in `choices` werden ersetzt.
    public static func apply(_ choices: [UUID: ConflictChoice], to records: [TransferRecord], fs: RemoteFileSystem) async -> [TransferRecord] {
        var result: [TransferRecord] = []
        var taken: [String: Set<String>] = [:]
        for var record in records {
            switch choices[record.id] ?? .replace {
            case .replace:
                result.append(record)
            case .skip:
                continue
            case .keepBoth:
                switch record.direction {
                case .upload:
                    let parent = RemotePath.parent(record.remotePath)
                    if taken[parent] == nil { taken[parent] = Set(((try? await fs.list(parent)) ?? []).map(\.name)) }
                    let name = freeName(for: RemotePath.lastComponent(record.remotePath)) { taken[parent]?.contains($0) == true }
                    taken[parent]?.insert(name)
                    record.remotePath = RemotePath.join(parent, name)
                case .download:
                    let url = URL(fileURLWithPath: record.localPath)
                    let parent = url.deletingLastPathComponent()
                    let name = freeName(for: url.lastPathComponent) {
                        taken[parent.path]?.contains($0) == true
                            || FileManager.default.fileExists(atPath: parent.appendingPathComponent($0).path)
                    }
                    taken[parent.path, default: []].insert(name)
                    record.localPath = parent.appendingPathComponent(name).path
                }
                result.append(record)
            }
        }
        return result
    }

    /// „bild.jpg“ → „bild 2.jpg“, „bild 3.jpg“ … bis der Name frei ist. Mehrteilige Endungen wie „.tar.gz“ bleiben ganz.
    public static func freeName(for name: String, isTaken: (String) -> Bool) -> String {
        var stem = name
        var suffix = ""
        if let dot = name.dropFirst().firstIndex(of: ".") {
            var split = dot
            let lower = name.lowercased()
            if !lower.hasSuffix(".tar.gz") && !lower.hasSuffix(".tar.bz2") && !lower.hasSuffix(".tar.xz"),
               let last = name.lastIndex(of: "."), last != name.startIndex {
                split = last
            }
            stem = String(name[..<split])
            suffix = String(name[split...])
        }
        var counter = 2
        while isTaken("\(stem) \(counter)\(suffix)") { counter += 1 }
        return "\(stem) \(counter)\(suffix)"
    }
}
