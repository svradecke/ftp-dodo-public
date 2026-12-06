import XCTest
import DodoCore
import DodoConnect
import DodoTransfer
import DodoSync

/// Tests gegen einen echten SFTP-Server (Docker, siehe `docker-compose.yml`).
/// Laufen nur mit `DODO_SFTP_TESTS=1`, damit `swift test` ohne Docker grün bleibt.
final class SFTPIntegrationTests: XCTestCase {
    let host = ProcessInfo.processInfo.environment["DODO_SFTP_HOST"] ?? "127.0.0.1"
    let port = Int(ProcessInfo.processInfo.environment["DODO_SFTP_PORT"] ?? "2222")!
    let user = ProcessInfo.processInfo.environment["DODO_SFTP_USER"] ?? "dodo"
    let password = ProcessInfo.processInfo.environment["DODO_SFTP_PASSWORD"] ?? "dodo-test"
    /// Optional: Anmeldung per Schlüssel statt Passwort (z. B. gegen einen lokalen sshd ohne Docker).
    let keyPath = ProcessInfo.processInfo.environment["DODO_SFTP_KEY"]
    let keyPassphrase = ProcessInfo.processInfo.environment["DODO_SFTP_KEY_PASSPHRASE"]
    /// Ordner auf dem Server, in dem die Tests arbeiten dürfen.
    let baseDir = ProcessInfo.processInfo.environment["DODO_SFTP_DIR"] ?? "upload"
    /// Gemeinsamer Speicher bekannter Hosts: Der Server-Schlüssel wird nur einmal abgefragt und bestätigt.
    /// (Viele abgebrochene Anmeldungen hintereinander wertet OpenSSH als Angriff und sperrt die Quelle kurzzeitig.)
    static let sharedHosts = try! DodoDatabase()
    var dir: URL!
    var remoteDir = ""

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DODO_SFTP_TESTS"] == "1",
                          "Integrationstests sind aus. Start: docker compose up -d && DODO_SFTP_TESTS=1 swift test")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-it-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        remoteDir = "\(baseDir)/it-\(UUID().uuidString.prefix(8))"
    }

    override func tearDown() { if let dir { try? FileManager.default.removeItem(at: dir) } }

    func connect(password: String? = nil, store: KnownHostsStore? = nil, accept: Bool = true) async throws -> SFTPFileSystem {
        let policy = HostKeyPolicy(store: store ?? Self.sharedHosts) { _ in accept }
        let credentials = keyPath == nil || password != nil
            ? SFTPCredentials(username: user, secret: password ?? self.password)
            : SFTPCredentials(username: user, secret: keyPassphrase, privateKeyPath: keyPath)
        return try await SFTPFileSystem.connect(host: host, port: port, credentials: credentials, hostKeyPolicy: policy)
    }

    func connect(key: String, passphrase: String?) async throws -> SFTPFileSystem {
        try await SFTPFileSystem.connect(host: host, port: port,
                                         credentials: SFTPCredentials(username: user, secret: passphrase, privateKeyPath: key),
                                         hostKeyPolicy: HostKeyPolicy(store: Self.sharedHosts) { _ in true })
    }

    /// Schlüsselvarianten: `DODO_SFTP_KEYS_DIR` enthält client (Ed25519), client_enc (Ed25519 mit Passphrase), client_rsa.
    func testKeyAuthenticationVariants() async throws {
        guard let keys = ProcessInfo.processInfo.environment["DODO_SFTP_KEYS_DIR"] else {
            throw XCTSkip("DODO_SFTP_KEYS_DIR nicht gesetzt")
        }
        for (name, passphrase) in [("client", nil), ("client_enc", "dodo-passphrase")] as [(String, String?)] {
            do {
                let fs = try await connect(key: keys + "/" + name, passphrase: passphrase)
                let home = try await fs.homeDirectory()
                XCTAssertTrue(home.hasPrefix("/"), name)
                await fs.disconnect()
            } catch {
                XCTFail("Schlüssel \(name): \(error)")
            }
        }
        // Bekannte Einschränkung: RSA wird nur mit SHA-1 signiert; aktuelle OpenSSH-Server lehnen das ab.
        // Der Nutzer bekommt dafür eine eigene, erklärende Meldung statt „Anmeldung fehlgeschlagen“.
        do {
            _ = try await connect(key: keys + "/client_rsa", passphrase: nil)
        } catch {
            XCTAssertEqual(error as? DodoError, .rsaKeyRejected)
        }
        for wrong in [nil, "falsch"] as [String?] {
            do {
                _ = try await connect(key: keys + "/client_enc", passphrase: wrong)
                XCTFail("Verschlüsselter Schlüssel ohne richtige Passphrase darf nicht funktionieren")
            } catch {
                XCTAssertEqual(error as? DodoError, .keyPassphraseWrong)
            }
        }
        do {
            _ = try await connect(key: keys + "/gibt-es-nicht", passphrase: nil)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? DodoError, .keyFileUnreadable(keys + "/gibt-es-nicht"))
        }
        // Ein Schlüssel, den der Server nicht kennt (hier: der Host-Key), wird sauber als Anmeldefehler gemeldet.
        do {
            _ = try await connect(key: keys + "/host_key", passphrase: nil)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? DodoError, .authenticationFailed)
        }
    }

    func testUnreachableHostIsClearError() async throws {
        do {
            _ = try await SFTPFileSystem.connect(host: "127.0.0.1", port: 1, credentials: SFTPCredentials(username: "x", secret: "x"),
                                                 hostKeyPolicy: HostKeyPolicy(store: try DodoDatabase()) { _ in true })
            XCTFail()
        } catch {
            XCTAssertEqual(error as? DodoError, .hostUnreachable("127.0.0.1"))
        }
    }

    func testWrongPasswordIsAuthenticationError() async throws {
        do {
            _ = try await connect(password: "falsch")
            XCTFail("Anmeldung hätte scheitern müssen")
        } catch {
            XCTAssertEqual(error as? DodoError, .authenticationFailed)
        }
    }

    func testHostKeyIsRememberedRejectedAndChangeDetected() async throws {
        let db = try DodoDatabase()
        do {
            _ = try await connect(store: db, accept: false)
            XCTFail("Abgelehnter Schlüssel darf nicht verbinden")
        } catch {
            XCTAssertEqual(error as? DodoError, .hostKeyRejected)
        }
        XCTAssertNil(try db.knownHost(host: host, port: port))

        let fs = try await connect(store: db, accept: true)
        await fs.disconnect()
        let known = try XCTUnwrap(try db.knownHost(host: host, port: port))
        XCTAssertTrue(known.fingerprint.hasPrefix("SHA256:"))

        // Bekannter Schlüssel: verbindet, ohne zu fragen (accept: false würde sonst scheitern).
        let again = try await connect(store: db, accept: false)
        await again.disconnect()

        // Anderer gespeicherter Schlüssel → Warnung „geändert“.
        try db.trust(KnownHost(host: host, port: port, keyType: known.keyType, fingerprint: "SHA256:gefaelscht"))
        do {
            _ = try await connect(store: db, accept: false)
            XCTFail("Geänderter Schlüssel darf nicht verbinden")
        } catch {
            XCTAssertEqual(error as? DodoError, .hostKeyChanged(host))
        }
    }

    /// Viele Auflistungen über eine Verbindung: Die SFTP-Bibliothek schließt Ordner-Handles nicht. Ohne Gegenmaßnahme
    /// lehnt der Server nach einigen hundert Auflistungen jede weitere Anfrage ab („Failure“), auch Uploads.
    func testManyListingsDoNotExhaustTheSession() async throws {
        let fs = try await connect()
        try await fs.createDirectories(remoteDir)
        let local = dir.appendingPathComponent("a.txt")
        try Data("hallo".utf8).write(to: local)
        try await fs.upload(localURL: local, to: remoteDir + "/a.txt", resumeFrom: 0, progress: { _ in })
        for round in 0..<1500 {
            do {
                let items = try await fs.list(remoteDir)
                XCTAssertEqual(items.map(\.name), ["a.txt"])
            } catch {
                return XCTFail("Auflistung \(round + 1) schlug fehl: \(error)")
            }
        }
        // Dasselbe gleichzeitig, wie bei mehreren Uploads in verschiedene Ordner.
        let target = remoteDir
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<100 {
                        let items = try await fs.list(target)
                        XCTAssertEqual(items.map(\.name), ["a.txt"])
                    }
                }
            }
            try await group.waitForAll()
        }
        // Danach muss die Verbindung noch für alles andere taugen.
        try await fs.upload(localURL: local, to: remoteDir + "/b.txt", resumeFrom: 0, progress: { _ in })
        try await fs.removeFile(remoteDir + "/a.txt")
        try await fs.removeFile(remoteDir + "/b.txt")
        try await fs.removeDirectory(remoteDir)
        await fs.disconnect()
    }

    func testFileOperations() async throws {
        let fs = try await connect()
        defer { Task { await fs.disconnect() } }
        try await fs.createDirectories(remoteDir + "/a/b")
        let local = dir.appendingPathComponent("hallo.txt")
        try Data("Hallo Dodo".utf8).write(to: local)
        try await fs.upload(localURL: local, to: remoteDir + "/a/hallo.txt", resumeFrom: 0, progress: { _ in })

        var names = try await fs.list(remoteDir + "/a").map(\.name).sorted()
        XCTAssertEqual(names, ["b", "hallo.txt"])
        let item = try await fs.stat(remoteDir + "/a/hallo.txt")
        XCTAssertEqual(item.size, 10)
        XCTAssertFalse(item.isDirectory)

        try await fs.rename(from: remoteDir + "/a/hallo.txt", to: remoteDir + "/a/b/Grüße.txt")
        try await fs.setPermissions(remoteDir + "/a/b/Grüße.txt", mode: 0o600)
        let moved = try await fs.stat(remoteDir + "/a/b/Grüße.txt")
        XCTAssertEqual(moved.permissions, 0o600)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try await fs.setModificationDate(remoteDir + "/a/b/Grüße.txt", date: date)
        let dated = try await fs.stat(remoteDir + "/a/b/Grüße.txt")
        XCTAssertEqual(dated.modified, date)

        try await fs.duplicateFile(remoteDir + "/a/b/Grüße.txt", to: remoteDir + "/a/b/Kopie.txt")
        names = try await fs.list(remoteDir + "/a/b").map(\.name).sorted()
        XCTAssertEqual(names, ["Grüße.txt", "Kopie.txt"])

        do {
            _ = try await fs.stat(remoteDir + "/nichts")
            XCTFail()
        } catch {
            XCTAssertEqual(error as? DodoError, .notFound(remoteDir + "/nichts"))
        }

        try await fs.removeRecursively(try await fs.stat(remoteDir))
        let exists = await fs.exists(remoteDir)
        XCTAssertFalse(exists)
    }

    func testLargeTransferRoundTripAndResume() async throws {
        let fs = try await connect()
        defer { Task { await fs.disconnect() } }
        try await fs.createDirectories(remoteDir)
        // Größe bewusst kein Vielfaches der Blockgröße.
        let data = Data((0..<3_000_123).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 7) })
        let source = dir.appendingPathComponent("gross.bin")
        try data.write(to: source)
        let remote = remoteDir + "/gross.bin"

        // Upload über die Engine, mittendrin pausieren und fortsetzen.
        let engine = TransferEngine(store: nil) { _ in fs }
        let up = TransferRecord(bookmarkID: UUID(), direction: .upload, localPath: source.path, remotePath: remote)
        await engine.enqueue([up])
        try await Task.sleep(for: .milliseconds(150))
        await engine.pause(up.id)
        try await Task.sleep(for: .milliseconds(300))
        await engine.resume(up.id)
        await engine.waitUntilIdle()
        let upState = await engine.snapshot().first?.record
        XCTAssertEqual(upState?.state, .completed, upState?.errorMessage ?? "")
        let uploadedSize = try await fs.stat(remote).size
        XCTAssertEqual(uploadedSize, Int64(data.count))

        // Download: Eine Teil-Datei unbekannter Herkunft wird nicht fortgesetzt, sondern ersetzt.
        let target = dir.appendingPathComponent("zurueck.bin")
        try data.prefix(1_500_000).write(to: URL(fileURLWithPath: target.path + TransferEngine.partSuffix))
        let down = TransferRecord(bookmarkID: UUID(), direction: .download, localPath: target.path, remotePath: remote)
        await engine.enqueue([down])
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: target), data, "Hoch- und wieder heruntergeladene Datei ist bitgleich")
        try await assertIntegrity(fs, base: remoteDir, dir: dir, serverChecksum: .sha256)
        try await fs.removeRecursively(try await fs.stat(remoteDir))
    }

    func testSyncAgainstRealServer() async throws {
        let fs = try await connect()
        defer { Task { await fs.disconnect() } }
        try await fs.createDirectories(remoteDir)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("eins".utf8).write(to: dir.appendingPathComponent("eins.txt"))
        try Data("zwei".utf8).write(to: dir.appendingPathComponent("sub/zwei.txt"))

        let options = SyncOptions(mode: .upload)
        let actions = try await SyncRunner.preview(fs: fs, localRoot: dir, remoteRoot: remoteDir, options: options)
        XCTAssertEqual(actions.map(\.relativePath), ["eins.txt", "sub/zwei.txt"])
        let engine = TransferEngine(store: nil) { _ in fs }
        try await SyncRunner.execute(actions, fs: fs, localRoot: dir, remoteRoot: remoteDir, bookmarkID: UUID(), engine: engine)
        await engine.waitUntilIdle()
        let second = try await SyncRunner.preview(fs: fs, localRoot: dir, remoteRoot: remoteDir, options: options)
        XCTAssertTrue(second.isEmpty, "Zweiter Lauf findet nichts mehr: \(second)")
        try await fs.removeRecursively(try await fs.stat(remoteDir))
    }
}
