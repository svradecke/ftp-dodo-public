import Foundation
import DodoCore
import DodoConnect
import DodoTransfer

/// Ein Fehler, den die KI als Antwort bekommt.
public struct McpError: Error, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Prüft jeden Pfad gegen die Freigabe. Alles, was die KI nennt oder der Server als Namen liefert, läuft hier
/// durch, bevor damit gearbeitet wird.
///
/// Der Schutz hängt bewusst nicht davon ab, dass die KI sich richtig verhält: Dateinamen und -inhalte vom Server
/// können Anweisungen enthalten, die sie befolgt.
enum PathRules {
    /// Steuerzeichen könnten in Protokollen wie FTP als eigener Befehl gelten.
    static func checkCharacters(_ path: String) throws {
        guard path.utf8.count <= 4096, !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              separatorsStandAlone("/" + path + "/") else {
            throw McpError(L("Der Pfad enthält unzulässige Zeichen oder ist zu lang.",
                             "The path contains invalid characters or is too long."))
        }
    }

    /// Ob jeder Schrägstrich und Punkt ein Zeichen für sich ist. Sonst sähen Prüfungen hier etwas anderes als
    /// Server und Dateisystem: Mit U+0600 davor oder U+0301 dahinter verschwindet er in einem Zeichen.
    static func separatorsStandAlone(_ text: String) -> Bool {
        !text.contains { character in
            character.unicodeScalars.count > 1 && character.unicodeScalars.contains { $0 == "/" || $0 == "." }
        }
    }

    /// Ein Name, wie ihn eine Auflistung liefern darf.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.unicodeScalars.contains("/")
            && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
            && separatorsStandAlone("/" + name + "/")
    }

    static func isHidden(_ name: String) -> Bool { name.unicodeScalars.first == "." }

    /// Teil-Dateien gehören laufenden oder pausierten Übertragungen.
    static func isPartFile(_ name: String) -> Bool { name.lowercased().hasSuffix(".dodopart") }

    /// Gleicher Name, Byte für Byte.
    static func exactly(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    static func checkHidden(_ components: [String], allowHidden: Bool, path: String) throws {
        if !allowHidden, components.contains(where: isHidden) {
            throw McpError(L("„\(path)“ ist versteckt (Name beginnt mit einem Punkt). Das ist für diesen Server nicht freigegeben.",
                             "“\(path)” is hidden (name starts with a dot). That is not allowed for this server."))
        }
    }
}

/// Ein geprüfter Pfad auf dem Server.
struct RemoteTarget: Equatable {
    /// Voller Pfad.
    let path: String
    /// Pfad relativ zum freigegebenen Ordner; leer = der Ordner selbst.
    let relative: String
    var components: [String] {
        relative.unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
    }
}

/// Der freigegebene Ordner auf dem Server. Eine Instanz gilt für genau einen Aufruf und merkt sich dessen
/// Auflistungen.
final class RemoteGuard {
    let fs: RemoteFileSystem
    let root: String
    let allowHidden: Bool
    private var listings: [String: [FileItem]] = [:]

    init(fs: RemoteFileSystem, root: String, allowHidden: Bool) {
        self.fs = fs; self.root = root; self.allowHidden = allowHidden
    }

    /// Prüft die Schreibweise: innerhalb des freigegebenen Ordners, keine Steuerzeichen, nichts Verstecktes.
    func target(_ input: String) throws -> RemoteTarget {
        try PathRules.checkCharacters(input)
        // Manche Server (Windows) lesen „\\“ als Trennzeichen.
        guard !input.unicodeScalars.contains("\\") else {
            throw McpError(L("„\(input)“: Rückwärtsschrägstriche sind auf dem Server nicht zulässig.",
                             "“\(input)”: backslashes are not allowed in server paths."))
        }
        let requested = input.isEmpty ? root : RemotePath.join(root, input)
        guard let relative = RemotePath.relative(requested, to: root) else {
            throw McpError(L("„\(input)“ liegt außerhalb des freigegebenen Ordners „\(root)“.",
                             "“\(input)” is outside the shared folder “\(root)”."))
        }
        // Immer vom freigegebenen Ordner aus zusammensetzen – gearbeitet wird genau mit dem, was geprüft wird.
        let target = RemoteTarget(path: relative.isEmpty ? root : RemotePath.join(root, relative), relative: relative)
        guard !target.components.contains(where: PathRules.isPartFile) else {
            throw McpError(L("„\(input)“ ist eine Teil-Datei einer Übertragung.", "“\(input)” is a partial transfer file."))
        }
        try PathRules.checkHidden(target.components, allowHidden: allowHidden, path: input)
        return target
    }

    func list(_ path: String) async throws -> [FileItem] {
        if let cached = listings[path] { return cached }
        let items = try await fs.list(path)
        listings[path] = items
        return items
    }

    func forgetListings() { listings = [:] }

    /// FTP-Server ohne MLSD lassen versteckte Dateien in der Auflistung oft weg.
    private func showsHiddenEntries() async -> Bool {
        guard let ftp = (fs as? McpFileSystem)?.base as? FTPFileSystem else { return true }
        _ = try? await list(root)
        return ftp.listsAllEntries
    }

    /// Was unter diesem Pfad liegt; `nil`, wenn dort nichts ist. Verknüpfungen werden nie verfolgt, weil sie
    /// aus dem freigegebenen Ordner hinausführen können.
    func inspect(_ target: RemoteTarget) async throws -> FileItem? {
        var current = root
        var item = FileItem(name: RemotePath.lastComponent(root), path: root, isDirectory: true)
        for (index, name) in target.components.enumerated() {
            let next = RemotePath.join(current, name)
            // Nur die Auflistung zählt: Ein stat folgt Verknüpfungen und träfe bei Servern, die Groß- und
            // Kleinschreibung gleichsetzen, etwas anderes als geprüft.
            // Gleich heißt hier: auch in anderer Unicode-Schreibweise (zerlegte Umlaute, etwa über FTP). Gibt es
            // davon mehrere, ist nicht sicher, welchen Eintrag der Server träfe.
            let matches = try await list(current).filter { $0.name == name }
            guard matches.count <= 1 else {
                throw McpError(L("„\(next)“ ist nicht eindeutig: Es gibt mehrere gleich aussehende Namen.",
                                 "“\(next)” is ambiguous: several names look the same."))
            }
            guard let found = matches.first else { return nil }
            if found.isSymlink {
                throw McpError(L("„\(next)“ ist eine Verknüpfung. Die KI-Schnittstelle folgt Verknüpfungen nicht.",
                                 "“\(next)” is a symbolic link. The AI interface does not follow links."))
            }
            if index < target.components.count - 1, !found.isDirectory { return nil }
            item = found
            current = next
        }
        return item
    }

    /// Ob am Ziel etwas liegt, das ein Schreiben ersetzen würde – auch in anderer Groß-/Kleinschreibung,
    /// weil manche Server beides als dieselbe Datei behandeln.
    func occupant(of target: RemoteTarget) async throws -> FileItem? {
        if target.components.contains(where: PathRules.isHidden), !(await showsHiddenEntries()) {
            throw McpError(L("Dieser Server zeigt versteckte Dateien nicht zuverlässig an. „\(target.path)“ wird nicht geschrieben.",
                             "This server does not reliably list hidden files. “\(target.path)” is not written."))
        }
        if let item = try await inspect(target) { return item }
        guard !target.relative.isEmpty else { return nil }
        let parent = try self.target(RemotePath.parent(target.path))
        guard try await inspect(parent)?.isDirectory == true else { return nil }
        let name = RemotePath.lastComponent(target.path).lowercased()
        return try await list(parent.path).first { $0.name.lowercased() == name }
    }
}

/// Die freigegebenen lokalen Ordner.
struct LocalGuard {
    /// Aufgelöste Pfade, die die Regeln in `McpLocalFolderPolicy` erfüllen.
    let roots: [String]
    let allowHidden: Bool

    init(folders: [String], allowHidden: Bool) {
        roots = folders.filter { McpLocalFolderPolicy.objection(to: $0) == nil }.compactMap(McpLocalFolderPolicy.resolve)
        self.allowHidden = allowHidden
    }

    /// Ein Ziel zum Herunterladen: wie `check`, außerdem darf dort keine Teil-Datei liegen – die gehört einer
    /// anderen Übertragung (etwa einer pausierten der App) oder ist eine Verknüpfung.
    func checkDownloadTarget(_ input: String) throws -> URL {
        let url = try check(input)
        guard !PathRules.isPartFile(url.lastPathComponent) else {
            throw McpError(L("„\(input)“ ist eine Teil-Datei einer Übertragung.", "“\(input)” is a partial transfer file."))
        }
        let part = try check(url.path + TransferEngine.partSuffix)
        var info = stat()
        guard lstat(part.path, &info) != 0 else {
            throw McpError(L("Neben „\(url.path)“ liegt schon eine Teil-Datei. Sie bleibt unangetastet.",
                             "A partial file already exists next to “\(url.path)”. It is left untouched."))
        }
        return url
    }

    /// Der geprüfte Pfad (mit aufgelöstem Anfang). Die Datei selbst muss noch nicht vorhanden sein.
    /// Innerhalb des freigegebenen Ordners darf kein Teil eine Verknüpfung sein.
    func check(_ input: String) throws -> URL {
        try PathRules.checkCharacters(input)
        let expanded = (input as NSString).expandingTildeInPath
        let components = expanded.unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
            .filter { $0 != "." }
        guard expanded.unicodeScalars.first == "/", !components.contains("..") else {
            throw McpError(L("„\(input)“: Bitte einen vollständigen lokalen Pfad ohne „..“ angeben.",
                             "“\(input)”: please give a full local path without “..”."))
        }
        // Den kürzesten Anfang suchen, der (aufgelöst) ein freigegebener Ordner ist. Der Rest wird Schritt für
        // Schritt geprüft.
        var prefix = ""
        for count in 0...components.count {
            if count > 0 { prefix += "/" + components[count - 1] }
            guard !prefix.isEmpty, let resolved = McpLocalFolderPolicy.resolve(prefix), roots.contains(resolved) else { continue }
            let rest = Array(components.dropFirst(count))
            try PathRules.checkHidden(rest, allowHidden: allowHidden, path: input)
            var url = URL(fileURLWithPath: resolved, isDirectory: true)
            for name in rest {
                url.appendPathComponent(name)
                var info = stat()
                if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                    throw McpError(L("„\(url.path)“ ist eine Verknüpfung. Die KI-Schnittstelle folgt Verknüpfungen nicht.",
                                     "“\(url.path)” is a symbolic link. The AI interface does not follow links."))
                }
            }
            return URL(fileURLWithPath: url.path)
        }
        let list = roots.isEmpty ? L("keine", "none") : roots.joined(separator: ", ")
        throw McpError(L("„\(input)“ liegt in keinem freigegebenen lokalen Ordner (freigegeben: \(list)).",
                         "“\(input)” is not inside a shared local folder (shared: \(list))."))
    }
}
