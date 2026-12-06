import Foundation
import DodoCore

/// Meldet den Fortschritt als **absolute** Zahl lückenlos übertragener Bytes der Datei.
public typealias ProgressHandler = @Sendable (Int64) async -> Void

/// Protokoll-neutrale Sicht auf einen entfernten Dateibaum.
/// Die UI, die Transfer-Engine und die Synchronisation kennen nur dieses Protokoll –
/// weitere Protokolle (FTP, WebDAV, S3 …) kommen als weitere Implementierungen dazu.
public protocol RemoteFileSystem: AnyObject, Sendable {
    /// Ob Daten und Zugangsdaten verschlüsselt übertragen werden.
    var isEncrypted: Bool { get }
    /// Ob das Änderungsdatum nach einer Übertragung übernommen werden kann. Wenn nicht, vergleicht die
    /// Synchronisation gleich große Dateien nicht über das Datum.
    var preservesModificationDates: Bool { get }

    /// Ob ein Upload erst sichtbar wird, wenn er vollständig ist (S3). Sonst lädt die Warteschlange unter
    /// einem vorläufigen Namen hoch und benennt am Ende um.
    var uploadsAtomically: Bool { get }
    /// Prüfsumme, die der Server selbst berechnet – ohne die Datei erneut zu übertragen.
    /// `nil`, wenn der Server das nicht kann.
    func serverChecksum(_ path: String) async throws -> FileChecksum?

    func homeDirectory() async throws -> String
    func list(_ path: String) async throws -> [FileItem]
    func stat(_ path: String) async throws -> FileItem
    func createDirectory(_ path: String) async throws
    func removeFile(_ path: String) async throws
    /// Entfernt ein **leeres** Verzeichnis.
    func removeDirectory(_ path: String) async throws
    func rename(from: String, to: String) async throws
    func setPermissions(_ path: String, mode: UInt16) async throws
    func setModificationDate(_ path: String, date: Date) async throws

    /// Lädt `remotePath` nach `localURL`. `offset > 0` setzt einen abgebrochenen Download an dieser Stelle fort.
    func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws
    /// Lädt `localURL` nach `remotePath`. `offset > 0` setzt einen abgebrochenen Upload an dieser Stelle fort.
    func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws

    func disconnect() async
}

public extension RemoteFileSystem {
    var preservesModificationDates: Bool { true }
    var uploadsAtomically: Bool { false }
    func serverChecksum(_ path: String) async throws -> FileChecksum? { nil }

    /// Ersetzt `target` durch die fertig hochgeladene Datei `part`. Manche Server (SFTP, WebDAV) benennen nicht
    /// auf einen vorhandenen Namen um; dann geht die alte Datei erst unter einen Sicherungsnamen, die neue an ihren
    /// Platz, und erst danach wird die alte gelöscht. Es gibt keinen Augenblick, in dem keine der beiden Fassungen
    /// auf dem Server liegt: Bricht die Verbindung mittendrin ab, steht die alte Datei unter dem Sicherungsnamen
    /// (`…bak.dodopart`) und die neue unter dem vorläufigen.
    /// Liefert `true`, wenn dieser Umweg nötig war – der Aufrufer kann sich das für die nächsten Dateien merken.
    /// - Parameter needsSwap: ohne ersten Versuch gleich den Umweg nehmen.
    @discardableResult
    func replaceFile(_ target: String, with part: String, needsSwap: Bool = false) async throws -> Bool {
        if !needsSwap {
            do {
                try await rename(from: part, to: target)
                return false
            } catch {
                guard let existing = try? await stat(target), !existing.isDirectory else { throw error }
            }
        }
        let name = String(RemotePath.lastComponent(target).prefix(160))
        let backup = RemotePath.join(RemotePath.parent(target), "\(name).\(UUID().uuidString.prefix(8).lowercased()).bak.dodopart")
        try await rename(from: target, to: backup)
        do {
            try await rename(from: part, to: target)
        } catch {
            // Die alte Datei zurück an ihren Platz; geht auch das nicht, bleibt sie unter dem Sicherungsnamen.
            try? await rename(from: backup, to: target)
            throw error
        }
        try? await removeFile(backup)
        return true
    }

    /// Prüfsumme der entfernten Datei: vom Server, oder – wenn `readBack` – durch erneutes Lesen der Datei.
    func checksum(_ path: String, readBack: Bool) async throws -> FileChecksum? {
        if let sum = try? await serverChecksum(path) { return sum }
        try Task.checkCancellation()
        guard readBack else { return nil }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await download(remotePath: path, to: temp, resumeFrom: 0, progress: { _ in })
        return FileChecksum(algorithm: .sha256, hex: try FileChecksum.hash(of: temp, algorithm: .sha256), readBack: true)
    }

    func exists(_ path: String) async -> Bool {
        (try? await stat(path)) != nil
    }

    /// `mkdir -p`: legt alle fehlenden Zwischenverzeichnisse an.
    func createDirectories(_ path: String) async throws {
        let target = RemotePath.normalize(path)
        if target == "/" || target == "." { return }
        if let item = try? await stat(target), item.isDirectory { return }
        try await createDirectories(RemotePath.parent(target))
        do {
            try await createDirectory(target)
        } catch {
            // Ein paralleler Transfer kann das Verzeichnis inzwischen angelegt haben.
            guard let item = try? await stat(target), item.isDirectory else { throw error }
        }
    }

    /// Alle Einträge unterhalb von `root`, Verzeichnisse vor ihrem Inhalt. Symlinks auf Verzeichnisse werden nicht verfolgt.
    func walk(_ root: String) async throws -> [FileItem] {
        var result: [FileItem] = []
        var pending = [RemotePath.normalize(root)]
        while let dir = pending.popLast() {
            try Task.checkCancellation()
            for item in try await list(dir) {
                result.append(item)
                if item.isDirectory && !item.isSymlink { pending.append(item.path) }
            }
        }
        return result
    }

    /// Löscht eine Datei oder ein Verzeichnis samt Inhalt.
    func removeRecursively(_ item: FileItem) async throws {
        // Die Wurzel eines Servers wird nie im Ganzen gelöscht (etwa `dodo rm server:/`).
        let target = RemotePath.normalize(item.path)
        guard target != "/", target != ".", !target.isEmpty else {
            throw DodoError.generic(L("Der oberste Ordner des Servers wird nicht gelöscht.", "The server’s top folder is not deleted."))
        }
        guard item.isDirectory && !item.isSymlink else {
            try await removeFile(item.path)
            return
        }
        let children = try await walk(item.path)
        for child in children where !(child.isDirectory && !child.isSymlink) {
            try await removeFile(child.path)
        }
        // Tiefste Verzeichnisse zuerst.
        let dirs = children.filter { $0.isDirectory && !$0.isSymlink }.sorted { $0.path.count > $1.path.count }
        for dir in dirs { try await removeDirectory(dir.path) }
        try await removeDirectory(item.path)
    }

    /// Dupliziert eine Datei auf dem Server. SFTP kennt kein serverseitiges Kopieren,
    /// daher geht der Inhalt einmal über eine lokale Zwischendatei.
    func duplicateFile(_ path: String, to newPath: String) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-dup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await download(remotePath: path, to: temp, resumeFrom: 0, progress: { _ in })
        try await upload(localURL: temp, to: newPath, resumeFrom: 0, progress: { _ in })
    }
}

/// Liefert einen freien Namen wie "datei Kopie.txt", "datei Kopie 2.txt".
public func uniqueCopyName(for name: String, existing: Set<String>) -> String {
    let ext = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    let suffix = L("Kopie", "copy")
    var index = 1
    while true {
        let candidateBase = index == 1 ? "\(base) \(suffix)" : "\(base) \(suffix) \(index)"
        let candidate = ext.isEmpty ? candidateBase : "\(candidateBase).\(ext)"
        if !existing.contains(candidate) { return candidate }
        index += 1
    }
}
