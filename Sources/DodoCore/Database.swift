import Foundation
import GRDB

/// Lokale SQLite-Datenbank für Bookmarks, Verlauf, Transfers, bekannte Hosts und Einstellungen.
/// Alle Daten bleiben auf dem Gerät; Geheimnisse stehen hier nie.
public final class DodoDatabase: KnownHostsStore, Sendable {
    private let queue: DatabaseQueue

    /// Öffnet (oder erzeugt) die Datenbank an `url`.
    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        // App, Kommandozeile und MCP-Helfer greifen auf dieselbe Datei zu: kurz warten statt sofort zu scheitern.
        configuration.busyMode = .timeout(5)
        queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try Self.backUpBeforeMigrating(queue, url: url)
        try Self.migrator.migrate(queue)
    }

    /// Steht eine Umstellung der Datenbank an, wird vorher eine vollständige Kopie neben die Datei gelegt
    /// (`dodo.sqlite.vor-<Umstellung>.bak`). Weg zurück: App beenden, Kopie an die Stelle der Datei legen und die
    /// frühere Version der App starten. Die Umstellungen selbst laufen je in einer Transaktion; scheitert eine, bleibt
    /// die Datenbank auf dem Stand davor. Aufbewahrt werden die zwei jüngsten Kopien.
    static func backUpBeforeMigrating(_ queue: DatabaseQueue, url: URL) throws {
        let pending = try queue.read { db -> String? in
            let applied = try migrator.appliedIdentifiers(db)
            // Eine neue, leere Datenbank braucht keine Sicherung.
            guard !applied.isEmpty else { return nil }
            return migrator.migrations.first { !applied.contains($0) }
        }
        guard let pending else { return }
        let folder = url.deletingLastPathComponent(), name = url.lastPathComponent
        let backup = folder.appendingPathComponent("\(name).vor-\(pending).bak")
        try? FileManager.default.removeItem(at: backup)
        try queue.backup(to: DatabaseQueue(path: backup.path))
        let old = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(name + ".vor-") && $0.hasSuffix(".bak") }
            .map { folder.appendingPathComponent($0) }
            .sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
                    > (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast }
        for file in old.dropFirst(2) { try? FileManager.default.removeItem(at: file) }
    }

    /// Flüchtige Datenbank für Tests.
    public init() throws {
        queue = try DatabaseQueue()
        try Self.migrator.migrate(queue)
    }

    public static var defaultURL: URL {
        // Für Tests und Skripte: DODO_DB zeigt auf eine andere Datenbank (gilt für App und Kommandozeile).
        if let path = ProcessInfo.processInfo.environment["DODO_DB"], !path.isEmpty { return URL(fileURLWithPath: path) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ftp-dodo", isDirectory: true).appendingPathComponent("dodo.sqlite")
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "bookmark") { t in
                t.primaryKey("id", .blob)
                t.column("name", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("host", .text).notNull()
                t.column("port", .integer).notNull()
                t.column("username", .text).notNull()
                t.column("authMethod", .text).notNull()
                t.column("privateKeyPath", .text).notNull()
                t.column("remoteStartPath", .text).notNull()
                t.column("localStartPath", .text).notNull()
                t.column("colorHex", .text).notNull()
                t.column("symbol", .text).notNull()
                t.column("notes", .text).notNull()
                t.column("isFavorite", .boolean).notNull()
                t.column("maxConcurrentTransfers", .integer).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "history") { t in
                t.primaryKey("id", .blob)
                t.column("bookmarkID", .blob).notNull().indexed()
                    .references("bookmark", onDelete: .cascade)
                t.column("date", .datetime).notNull()
            }
            try db.create(table: "transfer") { t in
                t.primaryKey("id", .blob)
                t.column("bookmarkID", .blob).notNull()
                t.column("direction", .text).notNull()
                t.column("localPath", .text).notNull()
                t.column("remotePath", .text).notNull()
                t.column("totalBytes", .integer).notNull()
                t.column("transferredBytes", .integer).notNull()
                t.column("state", .text).notNull()
                t.column("priority", .integer).notNull()
                t.column("errorMessage", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
            }
            try db.create(table: "knownHost") { t in
                t.column("host", .text).notNull()
                t.column("port", .integer).notNull()
                t.column("keyType", .text).notNull()
                t.column("fingerprint", .text).notNull()
                t.column("addedAt", .datetime).notNull()
                t.primaryKey(["host", "port"])
            }
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "bookmark") { t in
                t.add(column: "region", .text).notNull().defaults(to: "")
                t.add(column: "plainHTTP", .boolean).notNull().defaults(to: false)
                t.add(column: "allowInvalidCertificate", .boolean).notNull().defaults(to: false)
                t.add(column: "agentForwarding", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "syncProfile") { t in
                t.primaryKey("id", .blob)
                t.column("bookmarkID", .blob).notNull().indexed().references("bookmark", onDelete: .cascade)
                t.column("localPath", .text).notNull()
                t.column("remotePath", .text).notNull()
                t.column("mode", .text).notNull()
                t.column("deleteOrphans", .boolean).notNull()
                t.column("intervalMinutes", .integer).notNull()
                t.column("lastChecked", .datetime)
            }
        }
        migrator.registerMigration("v3") { db in
            try db.alter(table: "bookmark") { t in
                t.add(column: "verification", .text).notNull().defaults(to: TransferVerification.checksum.rawValue)
            }
            try db.alter(table: "transfer") { t in
                t.add(column: "sourceSize", .integer)
                t.add(column: "sourceModified", .datetime)
            }
        }
        migrator.registerMigration("v4") { db in
            try db.alter(table: "bookmark") { t in
                t.add(column: "existingFilePolicy", .text).notNull().defaults(to: ExistingFilePolicy.ask.rawValue)
            }
        }
        migrator.registerMigration("v5") { db in
            try db.create(table: "mcpGrant") { t in
                t.primaryKey("bookmarkID", .blob).references("bookmark", onDelete: .cascade)
                t.column("access", .text).notNull()
                t.column("remoteRoot", .text).notNull()
                t.column("localFolders", .text).notNull()
                t.column("allowHidden", .boolean).notNull()
            }
            try db.create(table: "mcpLog") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("date", .datetime).notNull()
                t.column("tool", .text).notNull()
                t.column("bookmark", .text).notNull()
                t.column("detail", .text).notNull()
                t.column("success", .boolean).notNull()
                t.column("message", .text).notNull()
            }
        }
        migrator.registerMigration("v6") { db in
            try db.alter(table: "bookmark") { t in
                t.add(column: "hiddenFilePolicy", .text).notNull().defaults(to: HiddenFilePolicy.ask.rawValue)
            }
        }
        return migrator
    }

    // MARK: Bookmarks

    public func bookmarks() throws -> [Bookmark] {
        try queue.read { try Bookmark.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll($0) }
    }

    public func save(_ bookmark: Bookmark) throws {
        try queue.write { try bookmark.save($0) }
    }

    public func deleteBookmark(id: UUID) throws {
        _ = try queue.write { try Bookmark.deleteOne($0, key: id) }
    }

    // MARK: Verlauf

    public func recordConnection(bookmarkID: UUID, date: Date = Date()) throws {
        try queue.write { db in
            try HistoryEntry(bookmarkID: bookmarkID, date: date).insert(db)
            // Verlauf klein halten: nur die letzten 200 Einträge.
            try db.execute(sql: "DELETE FROM history WHERE id NOT IN (SELECT id FROM history ORDER BY date DESC LIMIT 200)")
        }
    }

    /// Zuletzt verwendete Bookmarks, jüngstes zuerst, jedes nur einmal.
    public func recentBookmarks(limit: Int = 10) throws -> [(bookmark: Bookmark, lastUsed: Date)] {
        try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT bookmarkID, MAX(date) AS lastUsed FROM history GROUP BY bookmarkID ORDER BY lastUsed DESC LIMIT ?
                """, arguments: [limit])
            return try rows.compactMap { row in
                let id: UUID = row["bookmarkID"]
                guard let bookmark = try Bookmark.fetchOne(db, key: id) else { return nil }
                return (bookmark, row["lastUsed"])
            }
        }
    }

    public func clearHistory() throws {
        _ = try queue.write { try HistoryEntry.deleteAll($0) }
    }

    // MARK: Überwachte Abgleiche

    public func syncProfiles() throws -> [SyncProfile] {
        try queue.read { try SyncProfile.order(Column("localPath")).fetchAll($0) }
    }

    public func save(_ profile: SyncProfile) throws {
        try queue.write { try profile.save($0) }
    }

    public func deleteSyncProfile(id: UUID) throws {
        _ = try queue.write { try SyncProfile.deleteOne($0, key: id) }
    }

    // MARK: Transfers

    public func saveTransfer(_ record: TransferRecord) throws {
        try queue.write { try record.save($0) }
    }

    public func deleteTransfer(id: UUID) throws {
        _ = try queue.write { try TransferRecord.deleteOne($0, key: id) }
    }

    public func allTransfers() throws -> [TransferRecord] {
        try queue.read { try TransferRecord.order(Column("createdAt")).fetchAll($0) }
    }

    // MARK: Bekannte Hosts

    public func knownHost(host: String, port: Int) throws -> KnownHost? {
        try queue.read { try KnownHost.fetchOne($0, key: ["host": host.lowercased(), "port": port]) }
    }

    public func trust(_ host: KnownHost) throws {
        var normalized = host
        normalized.host = host.host.lowercased()
        try queue.write { try normalized.save($0) }
    }

    public func forget(host: String, port: Int) throws {
        _ = try queue.write { try KnownHost.deleteOne($0, key: ["host": host.lowercased(), "port": port]) }
    }

    public func allKnownHosts() throws -> [KnownHost] {
        try queue.read { try KnownHost.order(Column("host")).fetchAll($0) }
    }

    // MARK: MCP-Schnittstelle (KI-Zugriff)

    /// Der Hauptschalter. Ohne ihn lehnt die Schnittstelle jeden Zugriff ab.
    public func mcpEnabled() -> Bool {
        let value = try? queue.read { try String.fetchOne($0, sql: "SELECT value FROM setting WHERE key = 'mcpEnabled'") }
        return value == "1"
    }

    public func setMcpEnabled(_ enabled: Bool) throws {
        try queue.write {
            try $0.execute(sql: "INSERT INTO setting (key, value) VALUES ('mcpEnabled', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           arguments: [enabled ? "1" : "0"])
        }
    }

    public func mcpGrants() throws -> [McpGrant] {
        try queue.read { try McpGrant.fetchAll($0) }
    }

    public func mcpGrant(for bookmarkID: UUID) throws -> McpGrant? {
        try queue.read { try McpGrant.fetchOne($0, key: bookmarkID) }
    }

    public func save(_ grant: McpGrant) throws {
        try queue.write { try grant.save($0) }
    }

    public func appendMcpLog(_ entry: McpLogEntry) throws {
        try queue.write { db in
            var entry = entry
            try entry.insert(db)
            // Protokoll klein halten: die letzten 1000 Zeilen.
            try db.execute(sql: "DELETE FROM mcpLog WHERE id <= (SELECT MAX(id) FROM mcpLog) - 1000")
        }
    }

    /// Neueste zuerst.
    public func mcpLog(limit: Int = 200) throws -> [McpLogEntry] {
        try queue.read { try McpLogEntry.order(Column("id").desc).limit(limit).fetchAll($0) }
    }

    public func clearMcpLog() throws {
        _ = try queue.write { try McpLogEntry.deleteAll($0) }
    }

    // MARK: Einstellungen

    public func loadSettings() -> AppSettings {
        let json = try? queue.read { try String.fetchOne($0, sql: "SELECT value FROM setting WHERE key = 'app'") }
        guard let json, let data = json.data(using: .utf8),
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return settings
    }

    public func saveSettings(_ settings: AppSettings) throws {
        let json = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        try queue.write {
            try $0.execute(sql: "INSERT INTO setting (key, value) VALUES ('app', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           arguments: [json])
        }
    }
}
