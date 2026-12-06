import Foundation
import GRDB

/// Was eine KI über die MCP-Schnittstelle bei einem Bookmark darf.
public enum McpAccess: String, Codable, CaseIterable, Sendable, Identifiable {
    case off, read, write
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .off: L("Kein Zugriff", "No access")
        case .read: L("Nur lesen", "Read only")
        case .write: L("Lesen und schreiben", "Read and write")
        }
    }
}

/// Die Freigabe eines Bookmarks für die MCP-Schnittstelle. Ohne Eintrag gibt es keinen Zugriff.
public struct McpGrant: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "mcpGrant"

    public var bookmarkID: UUID
    public var access: McpAccess
    /// Ordner auf dem Server, unterhalb dessen gearbeitet werden darf. Leer = Startordner des Bookmarks,
    /// sonst der Benutzerordner.
    public var remoteRoot: String
    /// Lokale Ordner, aus denen gelesen und in die geschrieben werden darf. Leer = keine lokalen Dateien.
    public var localFolders: [String]
    /// Ob Dateien und Ordner, deren Name mit einem Punkt beginnt, sichtbar und änderbar sind.
    public var allowHidden: Bool

    public init(bookmarkID: UUID, access: McpAccess = .off, remoteRoot: String = "", localFolders: [String] = [],
                allowHidden: Bool = false) {
        self.bookmarkID = bookmarkID; self.access = access; self.remoteRoot = remoteRoot
        self.localFolders = localFolders; self.allowHidden = allowHidden
    }
}

/// Eine Zeile im Protokoll der KI-Zugriffe. Enthält Pfade, nie Dateiinhalte oder Geheimnisse.
public struct McpLogEntry: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "mcpLog"
    public var id: Int64?
    public var date: Date
    public var tool: String
    public var bookmark: String
    public var detail: String
    public var success: Bool
    public var message: String

    public init(date: Date = Date(), tool: String, bookmark: String, detail: String, success: Bool, message: String) {
        self.date = date; self.tool = tool; self.bookmark = bookmark; self.detail = detail
        self.success = success; self.message = message
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// Welche lokalen Ordner sich überhaupt freigeben lassen. Gilt beim Eintragen in der App und noch einmal
/// bei jedem Zugriff.
public enum McpLocalFolderPolicy {
    /// Der Pfad mit aufgelösten Verknüpfungen, oder `nil`, wenn es ihn nicht gibt.
    public static func resolve(_ path: String) -> String? {
        guard let pointer = realpath((path as NSString).expandingTildeInPath, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    /// Warum dieser Ordner nicht freigegeben werden darf; `nil`, wenn nichts dagegen spricht.
    public static func objection(to path: String,
                                 home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String? {
        guard let resolved = resolve(path) else {
            return L("Den Ordner „\(path)“ gibt es nicht.", "The folder “\(path)” does not exist.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory), isDirectory.boolValue else {
            return L("„\(path)“ ist kein Ordner.", "“\(path)” is not a folder.")
        }
        // Das Dateisystem von macOS unterscheidet in der Regel keine Groß-/Kleinschreibung.
        let folder = resolved.lowercased()
        let userHome = (resolve(home) ?? home).lowercased()
        func isInside(_ child: String, _ parent: String) -> Bool { child == parent || child.hasPrefix(parent + "/") }

        if folder == "/" || isInside(userHome, folder) {
            return L("Der Benutzerordner und Ordner darüber lassen sich nicht freigeben. Wähle einen Unterordner.",
                     "The home folder and folders above it cannot be shared. Choose a subfolder.")
        }
        let system = ["/system", "/library", "/applications", "/usr", "/bin", "/sbin", "/private/etc", userHome + "/library"]
        // Auch Ordner darüber (etwa /private) schlössen sie ein.
        if system.contains(where: { isInside(folder, $0) || isInside($0, folder) }) {
            return L("System-, Programm- und Library-Ordner lassen sich nicht freigeben.",
                     "System, application and Library folders cannot be shared.")
        }
        if folder.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            return L("Versteckte Ordner (etwa ~/.ssh) lassen sich nicht freigeben.",
                     "Hidden folders (such as ~/.ssh) cannot be shared.")
        }
        return nil
    }
}
