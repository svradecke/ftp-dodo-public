import Foundation
import CryptoKit
import DodoCore
import DodoConnect
import DodoSync

/// Baut eine Verbindung zu einem Bookmark auf. In Tests durch ein Dateisystem im Speicher ersetzt.
public typealias McpConnector = @Sendable (Bookmark) async throws -> RemoteFileSystem

/// Meldet Fortschritt (erledigte und gesamte Bytes).
public typealias McpProgress = @Sendable (Int64, Int64) async -> Void

/// Führt die Befehle der MCP-Schnittstelle aus. Jeder Aufruf liest Hauptschalter und Freigabe neu aus der
/// Datenbank, damit ein Entzug in der App sofort wirkt.
public actor McpToolbox {
    let db: DodoDatabase
    let limits: McpLimits
    let log = ActivityLog()
    private let connector: McpConnector
    private var connections: [UUID: Connection] = [:]
    var plans: [String: SyncPlan] = [:]

    private struct Connection {
        let bookmark: Bookmark
        let fs: RemoteFileSystem
        var lastUsed: Date
    }

    /// Eine Vorschau, die `sync_apply` genau so ausführen darf.
    struct SyncPlan {
        let bookmarkID: UUID
        let localDirectory: String
        let remoteDirectory: String
        let mode: SyncMode
        let actions: [SyncAction]
        let created: Date
    }

    /// Alles, was ein Aufruf zu einem freigegebenen Server braucht.
    struct Context {
        let bookmark: Bookmark
        let grant: McpGrant
        let fs: RemoteFileSystem
        let remote: RemoteGuard
        let local: LocalGuard
    }

    public init(db: DodoDatabase, limits: McpLimits = McpLimits(), connector: @escaping McpConnector) {
        self.db = db
        self.limits = limits
        self.connector = connector
    }

    /// Führt einen Befehl aus und hält ihn im Protokoll fest.
    public func call(_ name: String, arguments: [String: JSONValue], progress: McpProgress? = nil) async -> (JSONValue, isError: Bool) {
        let tool = McpTool(rawValue: name)
        let bookmarkName = arguments["bookmark"]?.stringValue ?? ""
        do {
            guard let tool else { throw McpError(L("Unbekannter Befehl „\(name)“.", "Unknown tool “\(name)”.")) }
            guard db.mcpEnabled() else {
                throw McpError(L("Der KI-Zugriff ist ausgeschaltet. Einschalten in ftp-dodo unter Einstellungen ▸ KI-Zugriff.",
                                 "AI access is turned off. Turn it on in ftp-dodo under Settings ▸ AI Access."))
            }
            try tool.checkArguments(arguments)
            let result = try await run(tool, Arguments(values: arguments), progress: progress)
            record(name, bookmarkName, arguments, success: true, message: "")
            return (result, false)
        } catch {
            let message: String
            if let error = error as? McpError {
                message = error.message
            } else if error is CancellationError {
                message = L("Abgebrochen.", "Cancelled.")
            } else {
                message = Self.explain(error)
            }
            record(name, bookmarkName, arguments, success: false, message: message)
            return (.object(["error": .string(message)]), true)
        }
    }

    private static func explain(_ error: Error) -> String {
        switch error as? DodoError {
        case .hostKeyRejected, .hostKeyChanged:
            error.userMessage + " " + L("Die KI-Schnittstelle vertraut keinem neuen oder geänderten Server-Schlüssel. Bitte einmal in der App ftp-dodo verbinden und den Schlüssel prüfen.",
                                        "The AI interface never trusts a new or changed server key. Please connect once in the ftp-dodo app and check the key.")
        default:
            error.userMessage
        }
    }

    private func record(_ tool: String, _ bookmark: String, _ arguments: [String: JSONValue], success: Bool, message: String) {
        // Dateiinhalte gehören nicht ins Protokoll.
        let detail = arguments.filter { !["bookmark", "content"].contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(String(decoding: $0.value.serialized(), as: UTF8.self))" }
            .joined(separator: " ")
        try? db.appendMcpLog(McpLogEntry(tool: String(tool.prefix(60)), bookmark: String(bookmark.prefix(120)),
                                         detail: String(detail.prefix(600)), success: success,
                                         message: String(message.prefix(400))))
    }

    private func run(_ tool: McpTool, _ arguments: Arguments, progress: McpProgress?) async throws -> JSONValue {
        if tool == .listBookmarks { return try listBookmarks() }
        if tool == .syncApply { return try await syncApply(arguments, progress: progress) }
        let (bookmark, grant) = try permitted(try arguments.string("bookmark"), write: tool.needsWrite)
        return try await withContext(bookmark, grant) { context in
            switch tool {
            case .listDirectory: try await self.listDirectory(context, arguments)
            case .stat: try await self.stat(context, arguments)
            case .search: try await self.search(context, arguments)
            case .readFile: try await self.readFile(context, arguments)
            case .compare: try await self.compare(context, arguments)
            case .verify: try await self.verify(context, arguments)
            case .download: try await self.download(context, arguments, progress: progress)
            case .upload: try await self.upload(context, arguments, progress: progress)
            case .writeFile: try await self.writeFile(context, arguments)
            case .createDirectory: try await self.createDirectory(context, arguments)
            case .rename: try await self.rename(context, arguments)
            case .listBookmarks, .syncApply: throw McpError("internal")
            }
        }
    }

    // MARK: Freigabe und Verbindung

    private func shared() throws -> [(Bookmark, McpGrant)] {
        let grants = Dictionary(try db.mcpGrants().map { ($0.bookmarkID, $0) }, uniquingKeysWith: { a, _ in a })
        return try db.bookmarks().compactMap { bookmark in
            guard let grant = grants[bookmark.id], grant.access != .off else { return nil }
            return (bookmark, grant)
        }
    }

    /// Das Bookmark mit diesem Namen, sofern es (für diese Art Zugriff) freigegeben ist. Nicht freigegebene
    /// Bookmarks sehen aus wie nicht vorhandene.
    func permitted(_ name: String, write: Bool) throws -> (Bookmark, McpGrant) {
        let all = try shared()
        let matches = all.filter { $0.0.id.uuidString == name || $0.0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        guard let match = matches.first else {
            throw McpError(L("Kein freigegebenes Bookmark namens „\(name)“. list_bookmarks zeigt die freigegebenen.",
                             "No shared bookmark named “\(name)”. list_bookmarks shows the shared ones."))
        }
        guard matches.count == 1 else {
            throw McpError(L("Mehrere Bookmarks heißen „\(name)“. Bitte die id aus list_bookmarks verwenden.",
                             "Several bookmarks are named “\(name)”. Please use the id from list_bookmarks."))
        }
        guard !write || match.1.access == .write else {
            throw McpError(L("„\(name)“ ist nur zum Lesen freigegeben.", "“\(name)” is shared read-only."))
        }
        return match
    }

    func withContext<T>(_ bookmark: Bookmark, _ grant: McpGrant,
                        _ body: (Context) async throws -> T) async throws -> T {
        let fs = try await connection(to: bookmark)
        do {
            var root = grant.remoteRoot.isEmpty ? bookmark.remoteStartPath : grant.remoteRoot
            if root.isEmpty || !root.hasPrefix("/") {
                let home = try await fs.homeDirectory()
                root = root.isEmpty ? home : RemotePath.join(home, root)
            }
            root = RemotePath.normalize(root)
            try PathRules.checkCharacters(root)
            guard root.hasPrefix("/") else {
                throw McpError(L("Der freigegebene Ordner auf dem Server muss ein vollständiger Pfad sein.",
                                 "The shared server folder has to be a full path."))
            }
            let result = try await body(Context(bookmark: bookmark, grant: grant, fs: fs,
                                                remote: RemoteGuard(fs: fs, root: root, allowHidden: grant.allowHidden),
                                                local: LocalGuard(folders: grant.localFolders, allowHidden: grant.allowHidden)))
            connections[bookmark.id]?.lastUsed = Date()
            return result
        } catch {
            // Nach einem Fehler der Verbindung nicht trauen – der nächste Aufruf baut sie neu auf.
            if !(error is McpError) { await drop(bookmark.id) }
            throw error
        }
    }

    private func connection(to bookmark: Bookmark) async throws -> RemoteFileSystem {
        if let existing = connections[bookmark.id] {
            // Nach längerer Pause hat der Server die Verbindung womöglich geschlossen.
            if existing.bookmark == bookmark, Date().timeIntervalSince(existing.lastUsed) < 60 { return existing.fs }
            await drop(bookmark.id)
        }
        let fs = McpFileSystem(try await connector(bookmark))
        connections[bookmark.id] = Connection(bookmark: bookmark, fs: fs, lastUsed: Date())
        return fs
    }

    private func drop(_ id: UUID) async {
        if let old = connections.removeValue(forKey: id) { await old.fs.disconnect() }
    }

    public func shutdown() async {
        for id in Array(connections.keys) { await drop(id) }
    }
}

/// Gelesene Argumente eines Aufrufs.
struct Arguments {
    let values: [String: JSONValue]

    func string(_ key: String) throws -> String {
        guard let value = values[key]?.stringValue else {
            throw McpError(L("Argument „\(key)“ fehlt oder ist kein Text.", "Argument “\(key)” is missing or not a string."))
        }
        return value
    }

    func optionalString(_ key: String) -> String? { values[key]?.stringValue }
    func flag(_ key: String) -> Bool { values[key]?.boolValue ?? false }

    func number(_ key: String, default fallback: Int, in range: ClosedRange<Int>) -> Int {
        guard let value = values[key]?.intValue else { return fallback }
        return Int(min(max(value, Int64(range.lowerBound)), Int64(range.upperBound)))
    }

    func strings(_ key: String) throws -> [String] {
        guard let array = values[key]?.arrayValue, !array.isEmpty, array.allSatisfy({ $0.stringValue != nil }) else {
            throw McpError(L("Argument „\(key)“ muss eine Liste von Texten sein.", "Argument “\(key)” has to be a list of strings."))
        }
        return array.compactMap(\.stringValue)
    }
}

extension JSONValue {
    static func entry(_ item: FileItem, path: String) -> JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(item.name),
            "path": .string(path),
            "type": .string(item.isSymlink ? "symlink" : item.isDirectory ? "directory" : "file"),
        ]
        if !item.isDirectory { object["size"] = .int(item.size) }
        if let modified = item.modified { object["modified"] = .string(ISO8601DateFormatter().string(from: modified)) }
        if let mode = item.permissions { object["permissions"] = .string(Permissions.octal(mode)) }
        return .object(object)
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
