import Foundation
import DodoCore

/// Ein Eintrag einer Seite (lokal oder remote), Pfad relativ zum Synchronisations-Wurzelordner.
public struct SyncEntry: Hashable, Sendable {
    public var relativePath: String
    public var size: Int64
    public var modified: Date?
    public var isDirectory: Bool

    public init(relativePath: String, size: Int64 = 0, modified: Date? = nil, isDirectory: Bool = false) {
        self.relativePath = relativePath; self.size = size; self.modified = modified; self.isDirectory = isDirectory
    }
}

public enum SyncMode: String, CaseIterable, Sendable, Identifiable {
    /// Remote wird zum Abbild des lokalen Ordners.
    case upload
    /// Der lokale Ordner wird zum Abbild des Remote-Ordners.
    case download
    /// Beide Seiten werden zusammengeführt; die neuere Fassung gewinnt.
    case twoWay
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .upload: L("Lokal → Server (Spiegeln)", "Local → Server (mirror)")
        case .download: L("Server → Lokal (Spiegeln)", "Server → Local (mirror)")
        case .twoWay: L("Beide Richtungen", "Both directions")
        }
    }
}

public struct SyncOptions: Sendable {
    public var mode: SyncMode
    /// Beim Spiegeln: Dateien löschen, die es auf der Quellseite nicht (mehr) gibt.
    public var deleteOrphans: Bool
    /// Zeitstempel gelten innerhalb dieser Toleranz als gleich (FAT/SFTP runden auf Sekunden).
    public var timeTolerance: TimeInterval
    public var includeHidden: Bool
    /// Wildcard-Muster für Namen, die ignoriert werden (z. B. ".DS_Store", "*.tmp").
    public var excludePatterns: [String]
    /// `false`, wenn der Server das Änderungsdatum nach einem Upload nicht übernimmt (FTP ohne MFMT, WebDAV, S3).
    /// Gleich große Dateien gelten dann als gleich – sonst sähe jede frisch hochgeladene Datei „neuer“ aus.
    public var datesComparable: Bool

    public init(mode: SyncMode = .upload, deleteOrphans: Bool = false, timeTolerance: TimeInterval = 2,
                includeHidden: Bool = true, excludePatterns: [String] = [".DS_Store", "*" + ".dodopart"],
                datesComparable: Bool = true) {
        self.mode = mode; self.deleteOrphans = deleteOrphans; self.timeTolerance = timeTolerance
        self.includeHidden = includeHidden; self.excludePatterns = excludePatterns; self.datesComparable = datesComparable
    }

    /// Ob ein relativer Pfad wegen eines Musters oder als versteckte Datei übersprungen wird.
    public func excludes(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/").contains { part in
            let name = String(part)
            return (!includeHidden && name.hasPrefix(".")) || Glob.matchesAny(name, patterns: excludePatterns)
        }
    }
}

public enum SyncSide: String, Sendable { case local, remote
    public var other: SyncSide { self == .local ? .remote : .local }
}

public enum SyncOperation: String, Sendable {
    case upload, download, deleteLocal, deleteRemote, conflict
}

public enum SyncReason: String, Sendable {
    case onlyLocal, onlyRemote, localNewer, remoteNewer, sizeDiffers, destinationNewer, undecidable

    public var displayName: String {
        switch self {
        case .onlyLocal: L("Nur lokal vorhanden", "Only exists locally")
        case .onlyRemote: L("Nur auf dem Server vorhanden", "Only exists on the server")
        case .localNewer: L("Lokale Datei ist neuer", "Local file is newer")
        case .remoteNewer: L("Datei auf dem Server ist neuer", "Server file is newer")
        case .sizeDiffers: L("Größe unterscheidet sich", "Size differs")
        case .destinationNewer: L("Zieldatei ist neuer als die Quelle", "Destination is newer than the source")
        case .undecidable: L("Inhalt unterscheidet sich, Zeitstempel sind gleich", "Content differs, timestamps are equal")
        }
    }
}

public enum ConflictResolution: String, CaseIterable, Sendable, Identifiable {
    /// Quelle ersetzt das Ziel.
    case overwrite
    /// Nichts tun.
    case skip
    /// Vorhandene Zieldatei umbenennen, dann die Quelle unter dem Originalnamen ablegen.
    case rename
    /// Ziel unverändert lassen und die Quelle unter einem neuen Namen daneben ablegen.
    case keepBoth
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .overwrite: L("Überschreiben", "Overwrite")
        case .skip: L("Überspringen", "Skip")
        case .rename: L("Vorhandene umbenennen", "Rename existing")
        case .keepBoth: L("Beide behalten", "Keep both")
        }
    }
}

/// Eine geplante Änderung. Die Vorschau zeigt genau diese Liste; nichts wird ausgeführt, bevor der Nutzer bestätigt.
public struct SyncAction: Identifiable, Sendable, Equatable {
    public var relativePath: String
    public var operation: SyncOperation
    public var reason: SyncReason
    public var local: SyncEntry?
    public var remote: SyncEntry?
    /// Nur bei Konflikten: Welche Seite als Quelle dient (änderbar) und wie der Konflikt gelöst wird.
    public var conflictSource: SyncSide
    public var resolution: ConflictResolution
    /// In der Vorschau abwählbar.
    public var isEnabled: Bool

    public var id: String { relativePath }
    public var isDirectory: Bool { (local ?? remote)?.isDirectory ?? false }

    public init(relativePath: String, operation: SyncOperation, reason: SyncReason, local: SyncEntry? = nil,
                remote: SyncEntry? = nil, conflictSource: SyncSide = .local, resolution: ConflictResolution = .skip,
                isEnabled: Bool = true) {
        self.relativePath = relativePath; self.operation = operation; self.reason = reason
        self.local = local; self.remote = remote; self.conflictSource = conflictSource
        self.resolution = resolution; self.isEnabled = isEnabled
    }
}

/// Ein ausführbarer Einzelschritt, abgeleitet aus einer `SyncAction`.
public enum SyncStep: Equatable, Sendable {
    case upload(relativePath: String, as: String)
    case download(relativePath: String, as: String)
    case renameLocal(from: String, to: String)
    case renameRemote(from: String, to: String)
    case deleteLocal(relativePath: String, isDirectory: Bool)
    case deleteRemote(relativePath: String, isDirectory: Bool)
}

/// Reine Vergleichs- und Planungslogik – ohne Netzwerk und Dateisystem, daher vollständig unit-testbar.
public enum SyncPlanner {
    enum Comparison { case same, localNewer, remoteNewer, undecidable }

    static func compare(_ local: SyncEntry, _ remote: SyncEntry, tolerance: TimeInterval, datesComparable: Bool = true) -> Comparison {
        if !datesComparable, local.size == remote.size { return .same }
        var delta: TimeInterval?
        if let l = local.modified, let r = remote.modified { delta = l.timeIntervalSince(r) }
        if local.size == remote.size, delta.map({ abs($0) <= tolerance }) ?? true { return .same }
        guard let delta, abs(delta) > tolerance else { return .undecidable }
        return delta > 0 ? .localNewer : .remoteNewer
    }

    /// Vergleicht beide Seiten und liefert die nötigen Änderungen, sortiert nach Pfad.
    public static func plan(local: [SyncEntry], remote: [SyncEntry], options: SyncOptions) -> [SyncAction] {
        let localMap = Dictionary(local.filter { !options.excludes($0.relativePath) }.map { ($0.relativePath, $0) },
                                  uniquingKeysWith: { a, _ in a })
        let remoteMap = Dictionary(remote.filter { !options.excludes($0.relativePath) }.map { ($0.relativePath, $0) },
                                   uniquingKeysWith: { a, _ in a })
        var actions: [SyncAction] = []
        // Ist die Quellseite leer (falscher Ordner, nicht verbundenes Laufwerk), wird das Löschen am Ziel gar nicht
        // angeboten: Das Spiegeln würde sonst das ganze Ziel leeren.
        let deleteOrphans = options.deleteOrphans && !sourceIsEmpty(localCount: localMap.count, remoteCount: remoteMap.count, mode: options.mode)

        for path in Set(localMap.keys).union(remoteMap.keys) {
            let l = localMap[path], r = remoteMap[path]
            switch (l, r) {
            case let (l?, nil):
                switch options.mode {
                case .upload, .twoWay:
                    // Ordner entstehen beim Übertragen ihrer Dateien; nur leere Ordner brauchen einen eigenen Schritt.
                    if !l.isDirectory || !localMap.keys.contains(where: { $0.hasPrefix(path + "/") }) {
                        actions.append(SyncAction(relativePath: path, operation: .upload, reason: .onlyLocal, local: l))
                    }
                case .download:
                    if deleteOrphans {
                        actions.append(SyncAction(relativePath: path, operation: .deleteLocal, reason: .onlyLocal, local: l))
                    }
                }
            case let (nil, r?):
                switch options.mode {
                case .download, .twoWay:
                    if !r.isDirectory || !remoteMap.keys.contains(where: { $0.hasPrefix(path + "/") }) {
                        actions.append(SyncAction(relativePath: path, operation: .download, reason: .onlyRemote, remote: r))
                    }
                case .upload:
                    if deleteOrphans {
                        actions.append(SyncAction(relativePath: path, operation: .deleteRemote, reason: .onlyRemote, remote: r))
                    }
                }
            case let (l?, r?):
                if l.isDirectory && r.isDirectory { continue }
                if l.isDirectory != r.isDirectory {
                    // Datei gegen Ordner: nie automatisch entscheiden.
                    actions.append(SyncAction(relativePath: path, operation: .conflict, reason: .undecidable, local: l, remote: r,
                                              conflictSource: options.mode == .download ? .remote : .local))
                    continue
                }
                let comparison = compare(l, r, tolerance: options.timeTolerance, datesComparable: options.datesComparable)
                if comparison == .same { continue }
                switch options.mode {
                case .upload:
                    if comparison == .remoteNewer {
                        actions.append(SyncAction(relativePath: path, operation: .conflict, reason: .destinationNewer,
                                                  local: l, remote: r, conflictSource: .local))
                    } else {
                        actions.append(SyncAction(relativePath: path, operation: .upload,
                                                  reason: comparison == .localNewer ? .localNewer : .sizeDiffers, local: l, remote: r))
                    }
                case .download:
                    if comparison == .localNewer {
                        actions.append(SyncAction(relativePath: path, operation: .conflict, reason: .destinationNewer,
                                                  local: l, remote: r, conflictSource: .remote))
                    } else {
                        actions.append(SyncAction(relativePath: path, operation: .download,
                                                  reason: comparison == .remoteNewer ? .remoteNewer : .sizeDiffers, local: l, remote: r))
                    }
                case .twoWay:
                    switch comparison {
                    case .localNewer:
                        actions.append(SyncAction(relativePath: path, operation: .upload, reason: .localNewer, local: l, remote: r))
                    case .remoteNewer:
                        actions.append(SyncAction(relativePath: path, operation: .download, reason: .remoteNewer, local: l, remote: r))
                    default:
                        actions.append(SyncAction(relativePath: path, operation: .conflict, reason: .undecidable, local: l, remote: r))
                    }
                }
            default: break
            }
        }

        // Wird ein Ordner gelöscht, sind eigene Löschschritte für seinen Inhalt überflüssig.
        let deletedDirs = actions.filter { ($0.operation == .deleteLocal || $0.operation == .deleteRemote) && $0.isDirectory }
            .map { $0.relativePath + "/" }
        actions.removeAll { action in
            (action.operation == .deleteLocal || action.operation == .deleteRemote)
                && deletedDirs.contains { action.relativePath.hasPrefix($0) }
        }
        return actions.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    /// Beim Spiegeln ist die Quellseite leer, das Ziel aber nicht: Dann würde das Ziel ganz geleert.
    static func sourceIsEmpty(localCount: Int, remoteCount: Int, mode: SyncMode) -> Bool {
        switch mode {
        case .upload: localCount == 0 && remoteCount > 0
        case .download: remoteCount == 0 && localCount > 0
        case .twoWay: false
        }
    }

    /// `true`, wenn „Verwaiste löschen“ gewählt ist, die Quellseite aber leer ist und deshalb nichts gelöscht wird.
    public static func deletionBlockedBecauseSourceIsEmpty(local: [SyncEntry], remote: [SyncEntry], options: SyncOptions) -> Bool {
        guard options.deleteOrphans else { return false }
        let l = local.filter { !options.excludes($0.relativePath) }.count
        let r = remote.filter { !options.excludes($0.relativePath) }.count
        return sourceIsEmpty(localCount: l, remoteCount: r, mode: options.mode)
    }

    /// Was beim Ausführen gelöscht würde: Anzahl der Einträge (Ordner samt Inhalt gezählt), die Namen der
    /// ausdrücklich gewählten Löschungen und der Anteil am Ziel.
    public struct DeletionSummary: Sendable, Equatable {
        public var items: Int
        public var destinationItems: Int
        public var names: [String]
        public var onServer: Bool
        public var share: Double { destinationItems == 0 ? 0 : Double(items) / Double(destinationItems) }
        /// Mehr als die Hälfte des Ziels.
        public var isLarge: Bool { items > 0 && share > 0.5 }
    }

    /// Fasst die aktivierten Löschungen einer Vorschau zusammen. `destination` sind die (nicht ausgeschlossenen)
    /// Einträge des Ziels vor dem Abgleich.
    public static func deletionSummary(of actions: [SyncAction], destination: [SyncEntry]) -> DeletionSummary? {
        let deletions = actions.filter { $0.isEnabled && ($0.operation == .deleteRemote || $0.operation == .deleteLocal) }
        guard let first = deletions.first else { return nil }
        let paths = Set(destination.map(\.relativePath))
        let dirs = deletions.filter(\.isDirectory).map { $0.relativePath + "/" }
        let names = Set(deletions.map(\.relativePath))
        let affected = paths.filter { path in names.contains(path) || dirs.contains { prefix in path.hasPrefix(prefix) } }.count
        return DeletionSummary(items: max(affected, deletions.count), destinationItems: max(paths.count, deletions.count),
                               names: deletions.map { $0.relativePath + ($0.isDirectory ? "/" : "") },
                               onServer: first.operation == .deleteRemote)
    }

    /// Übersetzt eine (ggf. vom Nutzer angepasste) Aktion in ausführbare Schritte.
    /// `existingLocal`/`existingRemote` sind die bekannten relativen Pfade – damit neue Namen garantiert frei sind.
    public static func steps(for action: SyncAction, existingLocal: Set<String>, existingRemote: Set<String>,
                             now: Date = Date()) -> [SyncStep] {
        guard action.isEnabled else { return [] }
        let path = action.relativePath
        switch action.operation {
        case .upload: return [.upload(relativePath: path, as: path)]
        case .download: return [.download(relativePath: path, as: path)]
        case .deleteLocal: return [.deleteLocal(relativePath: path, isDirectory: action.isDirectory)]
        case .deleteRemote: return [.deleteRemote(relativePath: path, isDirectory: action.isDirectory)]
        case .conflict:
            let toRemote = action.conflictSource == .local
            let transfer: (String) -> SyncStep = { name in
                toRemote ? .upload(relativePath: path, as: name) : .download(relativePath: path, as: name)
            }
            let destinationNames = toRemote ? existingRemote : existingLocal
            switch action.resolution {
            case .skip: return []
            case .overwrite: return [transfer(path)]
            case .rename:
                let backup = conflictName(for: path, existing: destinationNames, now: now)
                return [toRemote ? .renameRemote(from: path, to: backup) : .renameLocal(from: path, to: backup), transfer(path)]
            case .keepBoth:
                return [transfer(conflictName(for: path, existing: destinationNames, now: now))]
            }
        }
    }

    /// "bericht.txt" → "bericht (Konflikt 2026-11-17).txt"; bei Belegung mit laufender Nummer.
    public static func conflictName(for relativePath: String, existing: Set<String>, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        let label = "\(L("Konflikt", "conflict")) \(formatter.string(from: now))"
        let directory = (relativePath as NSString).deletingLastPathComponent
        let name = (relativePath as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var index = 1
        while true {
            let suffix = index == 1 ? label : "\(label) \(index)"
            let candidateName = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            let candidate = directory.isEmpty ? candidateName : directory + "/" + candidateName
            if !existing.contains(candidate) { return candidate }
            index += 1
        }
    }
}
