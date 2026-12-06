import XCTest
import DodoCore
import DodoConnect
import DodoTransfer
import DodoSync

/// Ein gemeinsamer Prüfablauf, den jedes Protokoll bestehen muss – gegen echte lokale Server.
/// Start: `Scripts/test-servers.sh start`, dann `DODO_PROTOCOL_TESTS=1 swift test --filter ProtocolIntegrationTests`.
/// Für System-SSH zusätzlich `Scripts/local-sftp-server.sh start` und die dort genannten Variablen.
final class ProtocolIntegrationTests: XCTestCase {
    var dir: URL!
    let user = "dodo", password = "dodo-test"

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DODO_PROTOCOL_TESTS"] == "1",
                          "Protokolltests sind aus. Start: Scripts/test-servers.sh start && DODO_PROTOCOL_TESTS=1 swift test")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-proto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { if let dir { try? FileManager.default.removeItem(at: dir) } }

    func pattern(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 / 251) }) }

    /// Der Ablauf: Ordner, Upload, Liste, Umbenennen, großer Transfer, Fortsetzen, Fehler, Synchronisation, Löschen.
    func conformance(_ fs: RemoteFileSystem, root: String, permissions: Bool = false, checksum: FileChecksum.Algorithm? = nil, file: StaticString = #filePath, line: UInt = #line) async throws {
        let base = RemotePath.join(root, "it-\(UUID().uuidString.prefix(8).lowercased())")
        try await fs.createDirectories(base + "/a/b")

        // Kleine Datei, Liste, Attribute
        let hello = dir.appendingPathComponent("hallo.txt")
        try Data("Hallo Dodo".utf8).write(to: hello)
        try await fs.upload(localURL: hello, to: base + "/a/hallo.txt", resumeFrom: 0, progress: { _ in })
        let listed = try await fs.list(base + "/a").sorted { $0.name < $1.name }
        XCTAssertEqual(listed.map(\.name), ["b", "hallo.txt"], file: file, line: line)
        XCTAssertEqual(listed.map(\.isDirectory), [true, false], file: file, line: line)
        XCTAssertEqual(listed.last?.size, 10, file: file, line: line)
        XCTAssertEqual(listed.last?.path, base + "/a/hallo.txt", file: file, line: line)
        let stat = try await fs.stat(base + "/a/hallo.txt")
        XCTAssertEqual(stat.size, 10, file: file, line: line)
        XCTAssertFalse(stat.isDirectory, file: file, line: line)
        let dirStat = try await fs.stat(base + "/a")
        XCTAssertTrue(dirStat.isDirectory, file: file, line: line)

        // Umbenennen in einen Unterordner, Name mit Leerzeichen, Umlaut und Sonderzeichen
        let tricky = base + "/a/b/Grüße & Co (1).txt"
        try await fs.rename(from: base + "/a/hallo.txt", to: tricky)
        let moved = try await fs.list(base + "/a/b").map(\.name)
        XCTAssertEqual(moved, ["Grüße & Co (1).txt"], file: file, line: line)
        let gone = await fs.exists(base + "/a/hallo.txt")
        XCTAssertFalse(gone, file: file, line: line)
        // Namen kommen Byte für Byte an: Umlaute dürfen nicht zerlegt werden (über FTP geschah das beim Umbenennen
        // und Anlegen, weil macOS Programmargumente zerlegt).
        try await assertExactNames(fs, base: base, source: hello, file: file, line: line)
        if permissions {
            try await fs.setPermissions(tricky, mode: 0o600)
            let mode = try await fs.stat(tricky).permissions
            XCTAssertEqual(mode, 0o600, file: file, line: line)
        }

        // Großer Transfer hin und zurück, bitgenau; Größe kein Vielfaches der Blockgröße
        let data = pattern(1_300_017)
        let big = dir.appendingPathComponent("gross.bin")
        try data.write(to: big)
        let progressBox = ProgressBox()
        try await fs.upload(localURL: big, to: base + "/gross.bin", resumeFrom: 0, progress: { await progressBox.set($0) })
        let uploadedSize = try await fs.stat(base + "/gross.bin").size
        XCTAssertEqual(uploadedSize, Int64(data.count), file: file, line: line)
        let reported = await progressBox.value
        XCTAssertEqual(reported, Int64(data.count), "Fortschritt meldet am Ende die volle Größe", file: file, line: line)
        let back = dir.appendingPathComponent("zurueck.bin")
        try await fs.download(remotePath: base + "/gross.bin", to: back, resumeFrom: 0, progress: { _ in })
        XCTAssertEqual(try Data(contentsOf: back), data, file: file, line: line)

        // Download fortsetzen: erste Hälfte liegt schon da
        let resumed = dir.appendingPathComponent("fortgesetzt.bin")
        try data.prefix(600_000).write(to: resumed)
        try await fs.download(remotePath: base + "/gross.bin", to: resumed, resumeFrom: 600_000, progress: { _ in })
        XCTAssertEqual(try Data(contentsOf: resumed), data, "Fortgesetzter Download ist bitgleich", file: file, line: line)

        // Über die Warteschlange: unterbrochener Upload, danach vollständig (mit oder ohne echtes Fortsetzen)
        let engine = TransferEngine(store: nil) { _ in fs }
        let record = TransferRecord(bookmarkID: UUID(), direction: .upload, localPath: big.path, remotePath: base + "/queue.bin")
        await engine.enqueue([record])
        try await Task.sleep(for: .milliseconds(40))
        await engine.pause(record.id)
        try await Task.sleep(for: .milliseconds(300))
        await engine.resume(record.id)
        await engine.waitUntilIdle()
        let queued = await engine.snapshot().first?.record
        XCTAssertEqual(queued?.state, .completed, queued?.errorMessage ?? "", file: file, line: line)
        let check = dir.appendingPathComponent("queue.bin")
        try await fs.download(remotePath: base + "/queue.bin", to: check, resumeFrom: 0, progress: { _ in })
        XCTAssertEqual(try Data(contentsOf: check), data, "Nach Pause und Fortsetzen ist die Datei bitgleich", file: file, line: line)

        // Fehlermeldung für Fehlendes
        do {
            _ = try await fs.stat(base + "/gibt-es-nicht")
            XCTFail("stat auf Fehlendes muss scheitern", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? DodoError, .notFound(base + "/gibt-es-nicht"), file: file, line: line)
        }

        // Synchronisation: nach dem ersten Lauf findet der zweite nichts mehr
        let site = dir.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: site.appendingPathComponent("css"), withIntermediateDirectories: true)
        try Data("<h1>x</h1>".utf8).write(to: site.appendingPathComponent("index.html"))
        try Data("body{}".utf8).write(to: site.appendingPathComponent("css/main.css"))
        try await fs.createDirectories(base + "/site")
        let actions = try await SyncRunner.preview(fs: fs, localRoot: site, remoteRoot: base + "/site", options: SyncOptions(mode: .upload))
        XCTAssertEqual(actions.map(\.relativePath), ["css/main.css", "index.html"], file: file, line: line)
        try await SyncRunner.execute(actions, fs: fs, localRoot: site, remoteRoot: base + "/site", bookmarkID: UUID(), engine: engine)
        await engine.waitUntilIdle()
        let second = try await SyncRunner.preview(fs: fs, localRoot: site, remoteRoot: base + "/site", options: SyncOptions(mode: .upload))
        XCTAssertTrue(second.isEmpty, "Zweiter Abgleich findet nichts mehr: \(second.map(\.relativePath))", file: file, line: line)

        try await assertIntegrity(fs, base: base, dir: dir, serverChecksum: checksum, file: file, line: line)

        try await assertMcp(fs, base: base, dir: dir, file: file, line: line)

        // Aufräumen
        try await fs.removeRecursively(try await fs.stat(base))
        let remains = await fs.exists(base)
        XCTAssertFalse(remains, file: file, line: line)
        await fs.disconnect()
    }

    func testFTP() async throws {
        let fs = FTPFileSystem(host: "127.0.0.1", port: 2121, username: user, password: password, useTLS: false)
        try await fs.connect()
        XCTAssertFalse(fs.isEncrypted)
        try await conformance(fs, root: "/")
    }

    func testFTPSRequiresTLSAndRejectsUntrustedCertificate() async throws {
        // Selbst signiertes Zertifikat: ohne ausdrückliche Ausnahme darf keine Verbindung entstehen.
        let strict = FTPFileSystem(host: "127.0.0.1", port: 2122, username: user, password: password, useTLS: true)
        do {
            try await strict.connect()
            XCTFail("Unbekanntes Zertifikat muss abgelehnt werden")
        } catch {
            XCTAssertTrue(error.userMessage.contains("TLS"), error.userMessage)
        }
        // Der Server verlangt TLS: ein Versuch ohne Verschlüsselung scheitert an der Anmeldung.
        let plain = FTPFileSystem(host: "127.0.0.1", port: 2122, username: user, password: password, useTLS: false)
        do {
            try await plain.connect()
            XCTFail("Klartext-Anmeldung muss scheitern")
        } catch {}
        let fs = FTPFileSystem(host: "127.0.0.1", port: 2122, username: user, password: password, useTLS: true, allowInvalidCertificate: true)
        try await fs.connect()
        XCTAssertTrue(fs.isEncrypted)
        try await conformance(fs, root: "/")
    }

    /// Ein Upload, der abgebrochen wird (auch bevor curl richtig läuft), endet sofort – kein Hängen, kein Absturz
    /// durch SIGPIPE. Bis 03.12.2026 blieb curl dann endlos auf der Eingabe stehen.
    func testCancelledFTPUploadEnds() async throws {
        let fs = FTPFileSystem(host: "127.0.0.1", port: 2121, username: user, password: password, useTLS: false)
        try await fs.connect()
        let source = dir.appendingPathComponent("abbruch.bin")
        try Data(repeating: 7, count: 4_000_000).write(to: source)
        for round in 0..<20 {
            let task = Task { try await fs.upload(localURL: source, to: "/abbruch-\(round).bin", resumeFrom: 0, progress: { _ in }) }
            if round % 2 == 1 { try await Task.sleep(for: .milliseconds(5)) }
            task.cancel()
            let started = Date()
            _ = await task.result
            XCTAssertLessThan(Date().timeIntervalSince(started), 10, "Runde \(round) hing")
        }
        for round in 0..<20 { try? await fs.removeFile("/abbruch-\(round).bin") }
    }

    func testFTPWrongPassword() async throws {
        let fs = FTPFileSystem(host: "127.0.0.1", port: 2121, username: user, password: "falsch", useTLS: false)
        do {
            try await fs.connect()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? DodoError, .authenticationFailed)
        }
    }

    func testWebDAV() async throws {
        let fs = try WebDAVFileSystem(host: "127.0.0.1", port: 8081, useTLS: false, username: user, password: password)
        try await fs.connect()
        try await conformance(fs, root: "/")
    }

    func testWebDAVWrongPassword() async throws {
        let fs = try WebDAVFileSystem(host: "127.0.0.1", port: 8081, useTLS: false, username: user, password: "falsch")
        do {
            try await fs.connect()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? DodoError, .authenticationFailed)
        }
    }

    func testS3() async throws {
        let fs = try S3FileSystem(endpoint: "127.0.0.1", port: 5005, useTLS: false, region: "eu-central-1",
                                  accessKey: "test", secretKey: "test")
        try await fs.connect()
        if await !fs.exists("/dodo-test") { try await fs.createDirectory("/dodo-test") }
        let buckets = try await fs.list("/").map(\.name)
        XCTAssertTrue(buckets.contains("dodo-test"))
        try await conformance(fs, root: "/dodo-test", checksum: .md5)
    }

    func testUnreachableServers() async throws {
        let ftp = FTPFileSystem(host: "127.0.0.1", port: 1, username: user, password: password, useTLS: false)
        do { try await ftp.connect(); XCTFail() } catch { XCTAssertEqual(error as? DodoError, .hostUnreachable("127.0.0.1")) }
        let dav = try WebDAVFileSystem(host: "127.0.0.1", port: 1, useTLS: false, username: user, password: password)
        do { try await dav.connect(); XCTFail() } catch { XCTAssertEqual(error as? DodoError, .hostUnreachable("127.0.0.1")) }
    }

    /// System-SSH gegen den lokalen sshd: Ed25519, RSA (mit der eingebauten Bibliothek nicht möglich) und Rückfragen.
    func testSystemSSH() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let keys = environment["DODO_SFTP_KEYS_DIR"], let root = environment["DODO_SFTP_DIR"] else {
            throw XCTSkip("DODO_SFTP_KEYS_DIR / DODO_SFTP_DIR nicht gesetzt (Scripts/local-sftp-server.sh start)")
        }
        let port = Int(environment["DODO_SFTP_PORT"] ?? "2222")!
        let prompts = PromptLog()
        let answer: SSHPromptHandler = { request in
            await prompts.add(request)
            switch request.kind {
            case .confirm: return "yes"                                   // unbekannter Server
            case .secret: return request.text.contains("passphrase") ? "dodo-passphrase" : nil
            case .info: return ""
            }
        }
        // Eigene, leere known_hosts-Datei: ssh fragt beim ersten Mal über unseren Dialog nach, und die echte
        // ~/.ssh/known_hosts des Entwicklers bleibt unberührt.
        let knownHosts = dir.appendingPathComponent("known_hosts").path
        for key in ["client", "client_rsa", "client_enc"] {
            let fs = try await SystemSSHFileSystem.connect(host: "127.0.0.1", port: port, username: NSUserName(),
                                                           identityFile: keys + "/" + key, knownHostsFile: knownHosts, prompt: answer)
            let home = try await fs.homeDirectory()
            XCTAssertTrue(home.hasPrefix("/"), key)
            if key == "client_rsa" {
                try await conformance(fs, root: root, permissions: true, checksum: .sha256)
            } else {
                await fs.disconnect()
            }
        }
        // Die MCP-Schnittstelle verlangt bekannte Server: ssh fragt dann nicht, sondern bricht ab.
        do {
            _ = try await SystemSSHFileSystem.connect(host: "127.0.0.1", port: port, username: NSUserName(),
                                                      identityFile: keys + "/client", knownHostsFile: dir.appendingPathComponent("empty").path,
                                                      strictHostKeys: true, prompt: answer)
            XCTFail("Unbekannter Server muss abgelehnt werden")
        } catch {
            XCTAssertEqual(error as? DodoError, .hostKeyRejected)
        }
        let asked = await prompts.requests
        XCTAssertTrue(asked.contains { $0.kind == .secret && $0.text.contains("passphrase") }, "Passphrase wurde über den App-Dialog erfragt")
        XCTAssertEqual(asked.filter { $0.kind == .confirm }.count, 1, "Der unbekannte Server wurde genau einmal bestätigt, danach gemerkt")
    }
}

/// Legt Ordner und Dateien mit zusammengesetzten Umlauten an und prüft, dass der Server genau diese Bytes führt.
func assertExactNames(_ fs: RemoteFileSystem, base: String, source: URL, file: StaticString, line: UInt) async throws {
    let folder = "B\u{fc}ro \u{c4}", first = "f\u{fc}r.txt", second = "\u{d6}l \"neu\" \u{fc}.txt"
    let directory = base + "/umlaut"
    func names(_ path: String) async throws -> [[Unicode.Scalar]] {
        try await fs.list(path).map { Array($0.name.unicodeScalars) }
    }
    try await fs.createDirectory(directory)
    try await fs.createDirectory(directory + "/" + folder)
    var found = try await names(directory)
    XCTAssertEqual(found, [Array(folder.unicodeScalars)], "Ordnername", file: file, line: line)
    let inside = directory + "/" + folder
    try await fs.upload(localURL: source, to: inside + "/" + first, resumeFrom: 0, progress: { _ in })
    found = try await names(inside)
    XCTAssertEqual(found, [Array(first.unicodeScalars)], "hochgeladener Name", file: file, line: line)
    try await fs.rename(from: inside + "/" + first, to: inside + "/" + second)
    found = try await names(inside)
    XCTAssertEqual(found, [Array(second.unicodeScalars)], "umbenannter Name", file: file, line: line)
    try await fs.removeFile(inside + "/" + second)
    try await fs.removeDirectory(inside)
    try await fs.removeDirectory(directory)
}

actor ProgressBox {
    var value: Int64 = 0
    func set(_ bytes: Int64) { value = max(value, bytes) }
}

actor PromptLog {
    var requests: [SSHPromptRequest] = []
    func add(_ request: SSHPromptRequest) { requests.append(request) }
}

/// Prüft gegen einen echten Server, dass die Warteschlange ein vorhandenes Ziel erst durch eine vollständige,
/// geprüfte Kopie ersetzt, keine Teil-Dateien hinterlässt und die erwartete Prüfsumme verwendet.
func assertIntegrity(_ fs: RemoteFileSystem, base: String, dir: URL, serverChecksum: FileChecksum.Algorithm?,
                     file: StaticString = #filePath, line: UInt = #line) async throws {
    let remote = base + "/sicher.bin"
    let local = dir.appendingPathComponent("sicher.bin")
    let bookmark = UUID()
    let log = ActivityLog()
    let engine = TransferEngine(store: nil, log: log) { _ in fs }
    await engine.setVerification(.full, for: bookmark)

    func upload(_ data: Data) async throws {
        try data.write(to: local)
        await engine.enqueue([TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: remote)])
        await engine.waitUntilIdle()
    }
    let first = Data((0..<70_001).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let second = Data((0..<150_003).map { _ in UInt8.random(in: 0...255) })
    try await upload(first)
    try await upload(second) // ersetzt die vorhandene Datei
    let records = await engine.snapshot().map(\.record)
    XCTAssertEqual(records.map(\.state), [.completed, .completed], records.compactMap(\.errorMessage).joined(separator: " | "), file: file, line: line)

    let algorithm = try await fs.serverChecksum(remote)?.algorithm
    XCTAssertEqual(algorithm, serverChecksum, "Prüfsumme vom Server", file: file, line: line)
    let names = try await fs.list(base).map(\.name)
    XCTAssertFalse(names.contains { $0.hasSuffix(".dodopart") }, "Keine Teil-Datei bleibt liegen: \(names)", file: file, line: line)

    let back = dir.appendingPathComponent("sicher-zurueck.bin")
    await engine.enqueue([TransferRecord(bookmarkID: bookmark, direction: .download, localPath: back.path, remotePath: remote)])
    await engine.waitUntilIdle()
    XCTAssertEqual(try? Data(contentsOf: back), second, "Ersetzte Datei ist bitgleich", file: file, line: line)

    // Alle drei Übertragungen wurden mit einer Prüfsumme kontrolliert (vom Server oder zurückgelesen).
    let expected = (serverChecksum ?? .sha256).displayName
    let verified = log.entries.filter { $0.level == .success && $0.message.contains(expected) }
    XCTAssertEqual(verified.count, 3, log.entries.map(\.message).joined(separator: " | "), file: file, line: line)
}
