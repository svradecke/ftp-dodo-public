import XCTest
import GRDB
@testable import DodoCore
import DodoConnect

final class RemotePathTests: XCTestCase {
    func testNormalize() {
        XCTAssertEqual(RemotePath.normalize("/var//www/./html/"), "/var/www/html")
        XCTAssertEqual(RemotePath.normalize("/a/b/../c"), "/a/c")
        XCTAssertEqual(RemotePath.normalize("/../.."), "/")
        XCTAssertEqual(RemotePath.normalize(""), ".")
        XCTAssertEqual(RemotePath.normalize("a/../../b"), "../b")
        XCTAssertEqual(RemotePath.normalize("/"), "/")
    }

    func testJoinParentAndLastComponent() {
        XCTAssertEqual(RemotePath.join("/var/www", "index.html"), "/var/www/index.html")
        XCTAssertEqual(RemotePath.join("/var/www/", "/etc/hosts"), "/etc/hosts")
        XCTAssertEqual(RemotePath.join("/", "a"), "/a")
        XCTAssertEqual(RemotePath.parent("/var/www"), "/var")
        XCTAssertEqual(RemotePath.parent("/var"), "/")
        XCTAssertEqual(RemotePath.parent("/"), "/")
        XCTAssertEqual(RemotePath.lastComponent("/var/www/"), "www")
        XCTAssertEqual(RemotePath.lastComponent("/"), "/")
    }

    func testRelativeAndAncestors() {
        XCTAssertEqual(RemotePath.relative("/a/b/c.txt", to: "/a"), "b/c.txt")
        XCTAssertEqual(RemotePath.relative("/a/b", to: "/"), "a/b")
        XCTAssertEqual(RemotePath.relative("/a", to: "/a"), "")
        XCTAssertNil(RemotePath.relative("/ab/c", to: "/a"), "Namenspräfix ist kein Unterordner")
        XCTAssertEqual(RemotePath.ancestors("/a/b"), ["/", "/a", "/a/b"])
    }

    func testNamesWithSpacesAndUnicode() {
        XCTAssertEqual(RemotePath.join("/Übung 1", "Größe & Maß.txt"), "/Übung 1/Größe & Maß.txt")
        XCTAssertEqual(RemotePath.fileExtension("/a/Foto.JPG"), "jpg")
        XCTAssertEqual(RemotePath.fileExtension("/a/.bashrc"), "")
    }
}

final class GlobAndPermissionTests: XCTestCase {
    func testGlob() {
        XCTAssertTrue(Glob.matches("index.html", pattern: "*.html"))
        XCTAssertTrue(Glob.matches("INDEX.HTML", pattern: "*.html"))
        XCTAssertFalse(Glob.matches("index.htm", pattern: "*.html"))
        XCTAssertTrue(Glob.matches("log1.txt", pattern: "log?.txt"))
        XCTAssertTrue(Glob.matches("Bericht 2026.pdf", pattern: "bericht"), "Ohne Wildcard: Teilstring")
        XCTAssertTrue(Glob.matches("anything", pattern: "  "))
        XCTAssertTrue(Glob.matchesAny(".DS_Store", patterns: ["*.tmp", ".DS_Store"]))
    }

    func testPermissions() {
        XCTAssertEqual(Permissions.symbolic(0o755), "rwxr-xr-x")
        XCTAssertEqual(Permissions.symbolic(0o640), "rw-r-----")
        XCTAssertEqual(Permissions.octal(0o644), "644")
        XCTAssertEqual(Permissions.octal(0o7), "007")
        XCTAssertEqual(Permissions.parseOctal("755"), 0o755)
        XCTAssertEqual(Permissions.parseOctal("0644"), 0o644)
        XCTAssertNil(Permissions.parseOctal("798"))
        XCTAssertNil(Permissions.parseOctal("75"))
    }
}

final class DatabaseTests: XCTestCase {
    func testBookmarkRoundTripAndDelete() throws {
        let db = try DodoDatabase()
        var bookmark = Bookmark(name: "Webserver", host: "example.org", username: "deploy", notes: "Produktion")
        try db.save(bookmark)
        bookmark.isFavorite = true
        try db.save(bookmark)
        XCTAssertEqual(try db.bookmarks(), [bookmark].map { b in var c = b; c.createdAt = try! db.bookmarks()[0].createdAt; return c })
        try db.deleteBookmark(id: bookmark.id)
        XCTAssertTrue(try db.bookmarks().isEmpty)
    }

    /// Umstellung von einer älteren Datenbank: vorher Sicherung, keine Daten verloren, und eine ältere App (die die
    /// neueste Umstellung nicht kennt) kann die neue Datei weiter lesen.
    func testMigrationBacksUpAndKeepsData() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("dodo.sqlite")
        // Stand von Build 63 (bis v5), mit einem Bookmark darin.
        do {
            let old = try DatabaseQueue(path: url.path)
            try DodoDatabase.migrator.migrate(old, upTo: "v5")
            try old.write { db in
                try db.execute(sql: """
                    INSERT INTO bookmark (id, name, kind, host, port, username, authMethod, privateKeyPath, remoteStartPath,
                        localStartPath, colorHex, symbol, notes, isFavorite, maxConcurrentTransfers, createdAt)
                    VALUES (?, 'Alt', 'sftp', 'example.org', 22, 'u', 'password', '', '/www', '', '#3B82F6', 'server.rack', '',
                        0, 4, CURRENT_TIMESTAMP)
                    """, arguments: [UUID()])
            }
        }
        let db = try DodoDatabase(url: url)
        let bookmark = try XCTUnwrap(try db.bookmarks().first)
        XCTAssertEqual(bookmark.name, "Alt")
        XCTAssertEqual(bookmark.remoteStartPath, "/www")
        XCTAssertEqual(bookmark.hiddenFilePolicy, .ask)
        let backup = dir.appendingPathComponent("dodo.sqlite.vor-v6.bak")
        let saved = try DatabaseQueue(path: backup.path)
        XCTAssertEqual(try saved.read { try String.fetchOne($0, sql: "SELECT name FROM bookmark") }, "Alt")
        XCTAssertFalse(try saved.read { try $0.columns(in: "bookmark").map(\.name).contains("hiddenFilePolicy") })
        // Ältere App: kennt v6 nicht, öffnet trotzdem ohne Fehler und liest das Bookmark.
        var older = DatabaseMigrator()
        for id in DodoDatabase.migrator.migrations.prefix(5) { older.registerMigration(id) { _ in } }
        let reopened = try DatabaseQueue(path: url.path)
        XCTAssertNoThrow(try older.migrate(reopened))
        XCTAssertEqual(try reopened.read { try String.fetchOne($0, sql: "SELECT name FROM bookmark") }, "Alt")
        // Ein zweites Öffnen ohne Umstellung legt keine weitere Kopie an.
        _ = try DodoDatabase(url: url)
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bak") }
        XCTAssertEqual(copies, ["dodo.sqlite.vor-v6.bak"])
    }

    /// Endet ein Hilfsprogramm vorzeitig, darf Schreiben in seine Eingabe nur scheitern, nicht das Programm beenden.
    func testWritingToEndedHelperIsAnErrorNotACrash() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        let pipe = Pipe()
        pipe.fileHandleForWriting.ignoresClosedReader()
        process.standardInput = pipe
        try process.run()
        process.waitUntilExit()
        try? pipe.fileHandleForReading.close()
        XCTAssertThrowsError(try pipe.fileHandleForWriting.write(contentsOf: Data(repeating: 1, count: 200_000)))
    }

    func testBookmarkNeverContainsSecrets() throws {
        let data = try JSONEncoder().encode(Bookmark(host: "h"))
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.map { $0.lowercased() }
        XCTAssertFalse(keys.contains { $0.contains("password") || $0.contains("secret") || $0.contains("passphrase") })
    }

    func testRecentBookmarksAreDistinctAndNewestFirst() throws {
        let db = try DodoDatabase()
        let a = Bookmark(name: "A", host: "a"), b = Bookmark(name: "B", host: "b")
        try db.save(a); try db.save(b)
        try db.recordConnection(bookmarkID: a.id, date: Date(timeIntervalSince1970: 100))
        try db.recordConnection(bookmarkID: b.id, date: Date(timeIntervalSince1970: 200))
        try db.recordConnection(bookmarkID: a.id, date: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(try db.recentBookmarks().map(\.bookmark.name), ["A", "B"])
        try db.deleteBookmark(id: a.id)
        XCTAssertEqual(try db.recentBookmarks().map(\.bookmark.name), ["B"], "Verlauf folgt dem Löschen des Bookmarks")
    }

    func testKnownHostVerdicts() throws {
        let db = try DodoDatabase()
        XCTAssertEqual(try db.verdict(host: "Example.org", port: 22, fingerprint: "SHA256:aaa"), .unknown)
        try db.trust(KnownHost(host: "Example.org", port: 22, keyType: "ssh-ed25519", fingerprint: "SHA256:aaa"))
        XCTAssertEqual(try db.verdict(host: "example.ORG", port: 22, fingerprint: "SHA256:aaa"), .trusted)
        XCTAssertEqual(try db.verdict(host: "example.org", port: 22, fingerprint: "SHA256:bbb"),
                       .changed(previousFingerprint: "SHA256:aaa"))
        XCTAssertEqual(try db.verdict(host: "example.org", port: 2222, fingerprint: "SHA256:aaa"), .unknown,
                       "Anderer Port ist ein anderer Server")
        try db.forget(host: "example.org", port: 22)
        XCTAssertEqual(try db.verdict(host: "example.org", port: 22, fingerprint: "SHA256:bbb"), .unknown)
    }

    func testSettingsAndTransfersPersist() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-\(UUID().uuidString)/db.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var settings = AppSettings()
        settings.defaultConcurrentTransfers = 5
        settings.editor = .vsCode
        let record = TransferRecord(bookmarkID: UUID(), direction: .upload, localPath: "/tmp/a", remotePath: "/a",
                                    totalBytes: 10, transferredBytes: 4, state: .paused, priority: .high)
        do {
            let db = try DodoDatabase(url: url)
            try db.saveSettings(settings)
            try db.saveTransfer(record)
        }
        let reopened = try DodoDatabase(url: url)
        XCTAssertEqual(reopened.loadSettings(), settings)
        let loaded = try XCTUnwrap(reopened.allTransfers().first)
        XCTAssertEqual(loaded.id, record.id)
        XCTAssertEqual(loaded.transferredBytes, 4)
        XCTAssertEqual(loaded.priority, .high)
        XCTAssertEqual(loaded.state, .paused)
    }
}

final class ModelV2Tests: XCTestCase {
    func testNewBookmarkFieldsAndSyncProfilesPersist() throws {
        let db = try DodoDatabase()
        let bookmark = Bookmark(name: "Speicher", kind: .s3, host: "s3.eu-central-1.amazonaws.com", port: 443, username: "key",
                                authMethod: .systemSSH, region: "eu-central-1", plainHTTP: true, allowInvalidCertificate: true,
                                agentForwarding: true)
        try db.save(bookmark)
        let loaded = try XCTUnwrap(db.bookmarks().first)
        XCTAssertEqual(loaded.region, "eu-central-1")
        XCTAssertEqual(loaded.authMethod, .systemSSH)
        XCTAssertTrue(loaded.plainHTTP && loaded.allowInvalidCertificate && loaded.agentForwarding)

        var profile = SyncProfile(bookmarkID: bookmark.id, localPath: "/l", remotePath: "/r", mode: "upload", deleteOrphans: true)
        try db.save(profile)
        profile.intervalMinutes = 30
        profile.lastChecked = Date(timeIntervalSince1970: 1_000)
        try db.save(profile)
        XCTAssertEqual(try db.syncProfiles(), [profile])
        try db.deleteBookmark(id: bookmark.id)
        XCTAssertTrue(try db.syncProfiles().isEmpty, "Abgleiche verschwinden mit ihrem Bookmark")
    }

    func testEncryptionIndicatorPerProtocol() {
        XCTAssertTrue(Bookmark(kind: .sftp, host: "h").isEncrypted)
        XCTAssertTrue(Bookmark(kind: .ftps, host: "h").isEncrypted)
        XCTAssertFalse(Bookmark(kind: .ftp, host: "h").isEncrypted)
        XCTAssertTrue(Bookmark(kind: .webdav, host: "h").isEncrypted)
        XCTAssertFalse(Bookmark(kind: .webdav, host: "h", plainHTTP: true).isEncrypted)
        XCTAssertFalse(Bookmark(kind: .s3, host: "h", plainHTTP: true).isEncrypted)
        XCTAssertEqual(ProtocolKind.allCases.filter { !$0.isImplemented }, [.googleDrive, .oneDrive, .dropbox])
    }
}

final class MiscTests: XCTestCase {
    override func tearDown() { L10n.override = nil }

    func testErrorsAreBilingualAndFreeOfJargon() {
        L10n.override = .german
        XCTAssertTrue(DodoError.authenticationFailed.fullMessage.contains("Anmeldung fehlgeschlagen"))
        XCTAssertTrue(DodoError.hostKeyChanged("srv").fullMessage.contains("Einstellungen"))
        L10n.override = .english
        XCTAssertTrue(DodoError.authenticationFailed.fullMessage.contains("Sign-in failed"))
        XCTAssertEqual(DodoError.notFound("/x").userMessage, "“/x” was not found.")
    }

    func testSecretStoreAndLogExport() throws {
        let store = InMemorySecretStore()
        try store.setSecret("geheim", for: "a")
        XCTAssertEqual(try store.secret(for: "a"), "geheim")
        try store.setSecret(nil, for: "a")
        XCTAssertNil(try store.secret(for: "a"))

        let log = ActivityLog(limit: 2)
        log.log("eins"); log.log("zwei", level: .error); log.log("drei")
        XCTAssertEqual(log.entries.map(\.message), ["zwei", "drei"])
        XCTAssertTrue(log.exportText().contains("[ERROR]  zwei"))
    }

    func testTransferFraction() {
        var record = TransferRecord(bookmarkID: UUID(), direction: .download, localPath: "/l/a.txt", remotePath: "/r/b.txt",
                                    totalBytes: 200, transferredBytes: 50)
        XCTAssertEqual(record.fraction, 0.25)
        XCTAssertEqual(record.fileName, "b.txt")
        record.totalBytes = 0
        XCTAssertEqual(record.fraction, 0)
    }
}
