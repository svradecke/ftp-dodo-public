import XCTest
import DodoCore
import DodoConnect
@testable import DodoTransfer

final class MemoryStore: TransferStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UUID: TransferRecord] = [:]
    func saveTransfer(_ record: TransferRecord) throws { lock.withLock { items[record.id] = record } }
    func deleteTransfer(id: UUID) throws { lock.withLock { items[id] = nil } }
    func allTransfers() throws -> [TransferRecord] { lock.withLock { items.values.sorted { $0.createdAt < $1.createdAt } } }
}

final class TransferEngineTests: XCTestCase {
    var dir: URL!
    let bookmark = UUID()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func randomData(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }

    func makeEngine(_ fs: InMemoryFileSystem, store: TransferStore? = nil, limit: Int = 2) -> TransferEngine {
        TransferEngine(store: store, defaultLimit: limit) { _ in fs }
    }

    func state(_ engine: TransferEngine, _ id: UUID) async -> TransferRecord? {
        await engine.snapshot().first { $0.id == id }?.record
    }

    func waitFor(_ engine: TransferEngine, _ id: UUID, _ wanted: TransferState, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await state(engine, id)?.state == wanted { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Zustand \(wanted) nicht erreicht, ist \(String(describing: await state(engine, id)?.state))")
    }

    func testUploadCreatesParentDirectoriesAndCompletes() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(20_000)
        let local = dir.appendingPathComponent("a.bin")
        try data.write(to: local)
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: "/deep/er/a.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        let result = await state(engine, record.id)
        XCTAssertEqual(result?.state, .completed)
        XCTAssertEqual(result?.transferredBytes, 20_000)
        let uploaded = await fs.data(at: "/deep/er/a.bin")
        XCTAssertEqual(uploaded, data)
    }

    func testDownloadUsesPartFileAndKeepsModificationDate() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(10_000)
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        await fs.addFile("/r/b.bin", data: data, modified: modified)
        let local = dir.appendingPathComponent("sub/b.bin")
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/r/b.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path + TransferEngine.partSuffix))
        let attributes = try FileManager.default.attributesOfItem(atPath: local.path)
        XCTAssertEqual(attributes[.modificationDate] as? Date, modified)
    }

    func testFailedDownloadResumesWhereItStopped() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(40_000)
        await fs.addFile("/big.bin", data: data)
        await fs.setFailAfterBytes(12_288)
        let local = dir.appendingPathComponent("big.bin")
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/big.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()

        let failed = await state(engine, record.id)
        XCTAssertEqual(failed?.state, .failed)
        XCTAssertNotNil(failed?.errorMessage)
        let partSize = try FileManager.default.attributesOfItem(atPath: local.path + TransferEngine.partSuffix)[.size] as? Int
        XCTAssertEqual(partSize, 12_288, "Teil-Datei bleibt für das Fortsetzen liegen")
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path), "Unvollständige Datei darf nie am Zielort stehen")

        await engine.resume(record.id)
        await engine.waitUntilIdle()
        let finished = await state(engine, record.id)
        XCTAssertEqual(finished?.state, .completed)
        XCTAssertEqual(try Data(contentsOf: local), data)
    }

    func testFailedUploadResumesWithoutGaps() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(40_000)
        let local = dir.appendingPathComponent("up.bin")
        try data.write(to: local)
        await fs.setFailAfterBytes(8_192)
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: "/up.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        let partial = await fs.data(at: record.remotePartPath)
        XCTAssertEqual(partial?.count, 8_192)
        let visible = await fs.data(at: "/up.bin")
        XCTAssertNil(visible, "Unter dem Zielnamen liegt keine halbe Datei")
        let failedState = await state(engine, record.id)?.state
        XCTAssertEqual(failedState, .failed)

        await engine.resume(record.id)
        await engine.waitUntilIdle()
        let uploaded = await fs.data(at: "/up.bin")
        XCTAssertEqual(uploaded, data)
        let leftover = await fs.data(at: record.remotePartPath)
        XCTAssertNil(leftover, "Die Teil-Datei ist nach dem Umbenennen weg")
    }

    func testFreshUploadOverwritesInsteadOfResuming() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/x.txt", data: Data("ALTER INHALT, LÄNGER".utf8))
        let local = dir.appendingPathComponent("x.txt")
        try Data("neu".utf8).write(to: local)
        let engine = makeEngine(fs)
        await engine.enqueue([TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: "/x.txt")])
        await engine.waitUntilIdle()
        let uploaded = await fs.data(at: "/x.txt")
        XCTAssertEqual(uploaded, Data("neu".utf8))
    }

    func testPauseAndResume() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(200_000)
        await fs.addFile("/p.bin", data: data)
        await fs.setChunkDelay(.milliseconds(2))
        let local = dir.appendingPathComponent("p.bin")
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/p.bin")
        await engine.enqueue([record])
        try await waitFor(engine, record.id, .running)
        try await Task.sleep(for: .milliseconds(40))
        await engine.pause(record.id)
        try await Task.sleep(for: .milliseconds(60))
        let paused = await state(engine, record.id)
        XCTAssertEqual(paused?.state, .paused)
        XCTAssertGreaterThan(paused?.transferredBytes ?? 0, 0)
        XCTAssertLessThan(paused?.transferredBytes ?? .max, 200_000)

        await fs.setChunkDelay(.zero)
        await engine.resume(record.id)
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), data)
    }

    func testCancelRemovesPartFile() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/c.bin", data: randomData(200_000))
        await fs.setChunkDelay(.milliseconds(2))
        let local = dir.appendingPathComponent("c.bin")
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/c.bin")
        await engine.enqueue([record])
        try await waitFor(engine, record.id, .running)
        try await Task.sleep(for: .milliseconds(30))
        await engine.cancel(record.id)
        await engine.waitUntilIdle()
        let cancelled = await state(engine, record.id)?.state
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path + TransferEngine.partSuffix))
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
    }

    func testConcurrencyLimitPerServer() async throws {
        let fs = InMemoryFileSystem()
        await fs.setChunkDelay(.milliseconds(1))
        var records: [TransferRecord] = []
        for i in 0..<6 {
            await fs.addFile("/f\(i).bin", data: randomData(30_000))
            records.append(TransferRecord(bookmarkID: bookmark, direction: .download,
                                          localPath: dir.appendingPathComponent("f\(i).bin").path, remotePath: "/f\(i).bin"))
        }
        let engine = makeEngine(fs, limit: 2)
        let monitor = Task { () -> Int in
            var peak = 0
            while !Task.isCancelled {
                peak = max(peak, await engine.snapshot().filter { $0.record.state == .running }.count)
                try? await Task.sleep(for: .milliseconds(2))
            }
            return peak
        }
        await engine.enqueue(records)
        await engine.waitUntilIdle()
        monitor.cancel()
        let peak = await monitor.value
        XCTAssertEqual(peak, 2, "Nie mehr als das Limit, aber das Limit wird ausgeschöpft")
        let states = await engine.snapshot().map(\.record.state)
        XCTAssertEqual(states, Array(repeating: .completed, count: 6))
    }

    func testHigherPriorityRunsFirst() async throws {
        let fs = InMemoryFileSystem()
        await fs.setChunkDelay(.milliseconds(1))
        let engine = makeEngine(fs, limit: 1)
        var records: [TransferRecord] = []
        for (i, priority) in [TransferPriority.normal, .low, .normal, .high].enumerated() {
            await fs.addFile("/q\(i).bin", data: randomData(8_000))
            records.append(TransferRecord(bookmarkID: bookmark, direction: .download,
                                          localPath: dir.appendingPathComponent("q\(i).bin").path, remotePath: "/q\(i).bin",
                                          priority: priority, createdAt: Date(timeIntervalSince1970: Double(i))))
        }
        await engine.enqueue(records)
        await engine.waitUntilIdle()
        let finishedOrder = await engine.snapshot().map(\.record).sorted { $0.finishedAt! < $1.finishedAt! }.map(\.remotePath)
        // Hoch zuerst, dann die beiden normalen in Reihenfolge ihres Eingangs, zuletzt niedrig.
        XCTAssertEqual(finishedOrder, ["/q3.bin", "/q0.bin", "/q2.bin", "/q1.bin"])
    }

    func testRestoreAfterRestartMarksActiveTransfersAsPausedAndResumes() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(30_000)
        await fs.addFile("/r.bin", data: data)
        let local = dir.appendingPathComponent("r.bin")
        // Zustand wie nach einem Absturz: Transfer „läuft“ laut Datenbank, 8192 Bytes liegen in der Teil-Datei.
        try data.prefix(8_192).write(to: URL(fileURLWithPath: local.path + TransferEngine.partSuffix))
        let store = MemoryStore()
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/r.bin",
                                    totalBytes: 30_000, transferredBytes: 8_192, state: .running)
        try store.saveTransfer(record)

        let engine = makeEngine(fs, store: store)
        await engine.restore()
        let restored = await state(engine, record.id)?.state
        XCTAssertEqual(restored, .paused)
        await engine.resume(record.id)
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), data)
        XCTAssertEqual(try store.allTransfers().first?.state, .completed)
    }

    func testMissingRemoteFileGivesClearError() async throws {
        let fs = InMemoryFileSystem()
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download,
                                    localPath: dir.appendingPathComponent("n.bin").path, remotePath: "/gibt-es-nicht.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        let result = await state(engine, record.id)
        XCTAssertEqual(result?.state, .failed)
        XCTAssertEqual(result?.errorMessage, DodoError.notFound("/gibt-es-nicht.bin").userMessage)
    }

    func testPlannerExpandsFolders() async throws {
        let root = dir.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("css/leer"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("bb".utf8).write(to: root.appendingPathComponent("css/main.css"))
        let plan = TransferPlanner.uploads(localURLs: [root], remoteDirectory: "/var/www", bookmarkID: bookmark)
        XCTAssertEqual(Set(plan.records.map(\.remotePath)), ["/var/www/site/index.html", "/var/www/site/css/main.css"])
        XCTAssertEqual(Set(plan.directories), ["/var/www/site", "/var/www/site/css", "/var/www/site/css/leer"])

        let fs = InMemoryFileSystem()
        await fs.addFile("/data/x/y.txt", data: Data("y".utf8))
        await fs.addFile("/data/z.txt", data: Data("z".utf8))
        let item = try await fs.stat("/data")
        let downloads = try await TransferPlanner.downloads(items: [item], fs: fs, localDirectory: dir, bookmarkID: bookmark)
        XCTAssertEqual(Set(downloads.map(\.localPath)), [dir.path + "/data/x/y.txt", dir.path + "/data/z.txt"])
    }

    func testHiddenItemsInFolders() async throws {
        let root = dir.appendingPathComponent(".projekt")   // selbst ausgewählt: zählt nicht als versteckt
        for path in ["index.html", ".env", ".git/config", "sub/.htaccess", "sub/.DS_Store", ".DS_Store"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
        let single = dir.appendingPathComponent(".DS_Store")
        try Data("x".utf8).write(to: single)
        let urls = [root, single]
        let selection = HiddenSelection.uploads(TransferPlanner.uploads(localURLs: urls, remoteDirectory: "/w", bookmarkID: bookmark),
                                                localURLs: urls, remoteDirectory: "/w")
        XCTAssertEqual(selection.finding, HiddenFinding(names: [".env", ".git", ".htaccess"], files: 3))
        let without = selection.result(includeHidden: false)
        XCTAssertEqual(Set(without.records.map(\.remotePath)), ["/w/.projekt/index.html", "/w/.DS_Store"])
        XCTAssertEqual(Set(without.directories), ["/w/.projekt", "/w/.projekt/sub"])
        let with = selection.result(includeHidden: true)
        XCTAssertEqual(with.records.count, 5)
        XCTAssertTrue(with.directories.contains("/w/.projekt/.git"))

        let fs = InMemoryFileSystem()
        await fs.addFile("/data/a.txt", data: Data("a".utf8))
        await fs.addFile("/data/.secret/key", data: Data("k".utf8))
        await fs.addFile("/data/.DS_Store", data: Data("d".utf8))
        let item = try await fs.stat("/data")
        let target = dir.appendingPathComponent("down")
        let plan = try await TransferPlanner.downloadPlan(items: [item], fs: fs, localDirectory: target, bookmarkID: bookmark)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "Planen legt nichts an")
        let download = HiddenSelection.downloads(plan, items: [item], localDirectory: target)
        XCTAssertEqual(download.finding, HiddenFinding(names: [".secret"], files: 1))
        let chosen = download.result(includeHidden: false)
        XCTAssertEqual(chosen.records.map(\.remotePath), ["/data/a.txt"])
        XCTAssertEqual(chosen.directories, [target.appendingPathComponent("data").path])
    }

    func testHiddenFilePolicyIsStored() throws {
        let db = try DodoDatabase()
        var saved = Bookmark(name: "x", host: "h")
        try db.save(saved)
        XCTAssertEqual(try db.bookmarks().first?.hiddenFilePolicy, .ask)
        saved.hiddenFilePolicy = .skip
        try db.save(saved)
        XCTAssertEqual(try db.bookmarks().first?.hiddenFilePolicy, .skip)
    }

    // MARK: Kein Bit darf verloren gehen

    func upload(_ fs: InMemoryFileSystem, _ data: Data, to remote: String = "/v.bin",
                mode: TransferVerification? = nil) async throws -> (TransferEngine, TransferRecord, URL) {
        let local = dir.appendingPathComponent(UUID().uuidString + ".bin")
        try data.write(to: local)
        let engine = makeEngine(fs)
        if let mode { await engine.setVerification(mode, for: bookmark) }
        let record = TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: remote)
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        return (engine, record, local)
    }

    func testInterruptedUploadLeavesExistingFileUntouchedAndKeepsPermissions() async throws {
        let fs = InMemoryFileSystem()
        let old = Data("alter Inhalt".utf8)
        await fs.addFile("/v.bin", data: old)
        try await fs.setPermissions("/v.bin", mode: 0o600)
        await fs.setFailAfterBytes(8_192)
        let data = randomData(40_000)
        let (engine, record, _) = try await upload(fs, data)
        let failed = await state(engine, record.id)?.state
        XCTAssertEqual(failed, .failed)
        let untouched = await fs.data(at: "/v.bin")
        XCTAssertEqual(untouched, old, "Die vorhandene Datei bleibt bis zum Schluss erhalten")

        await engine.resume(record.id)
        await engine.waitUntilIdle()
        let replaced = await fs.data(at: "/v.bin")
        XCTAssertEqual(replaced, data)
        let permissions = try await fs.stat("/v.bin").permissions
        XCTAssertEqual(permissions, 0o600)
        let names = try await fs.list("/").map(\.name)
        XCTAssertEqual(names, ["v.bin"])
    }

    func testUploadDoesNotResumeWhenLocalFileChanged() async throws {
        let fs = InMemoryFileSystem()
        await fs.setFailAfterBytes(8_192)
        let (engine, record, local) = try await upload(fs, randomData(40_000))
        // Gleiche Größe, anderer Inhalt, neues Änderungsdatum.
        let changed = randomData(40_000)
        try changed.write(to: local)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: local.path)
        await engine.resume(record.id)
        await engine.waitUntilIdle()
        let uploaded = await fs.data(at: "/v.bin")
        XCTAssertEqual(uploaded, changed, "Kein Gemisch aus altem Anfang und neuem Rest")
    }

    func testDownloadDoesNotResumeWhenRemoteFileChanged() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/d.bin", data: randomData(40_000), modified: Date(timeIntervalSince1970: 1_700_000_000))
        await fs.setFailAfterBytes(8_192)
        let local = dir.appendingPathComponent("d.bin")
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/d.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.path + TransferEngine.partSuffix))

        let changed = randomData(40_000)
        await fs.addFile("/d.bin", data: changed, modified: Date(timeIntervalSince1970: 1_700_000_500))
        await engine.resume(record.id)
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), changed, "Kein Gemisch aus altem Anfang und neuem Rest")
    }

    func testPartFileWithoutKnownSourceIsNotTrusted() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(20_000)
        await fs.addFile("/p.bin", data: data)
        let local = dir.appendingPathComponent("p.bin")
        // Fremde Teil-Datei gleichen Namens, z. B. von einem anderen Server.
        try Data(repeating: 0x55, count: 5_000).write(to: URL(fileURLWithPath: local.path + TransferEngine.partSuffix))
        let engine = makeEngine(fs)
        await engine.enqueue([TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/p.bin")])
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), data)
    }

    func testCorruptedUploadIsDetectedAndDiscarded() async throws {
        let fs = InMemoryFileSystem()
        let old = Data("alt".utf8)
        await fs.addFile("/v.bin", data: old)
        await fs.setCorruptNextTransfer(true)
        let data = randomData(30_000)
        let (engine, record, _) = try await upload(fs, data)
        let result = await state(engine, record.id)
        XCTAssertEqual(result?.state, .failed)
        XCTAssertEqual(result?.errorMessage, DodoError.verificationFailed("/v.bin").fullMessage)
        let untouched = await fs.data(at: "/v.bin")
        XCTAssertEqual(untouched, old, "Die beschädigte Kopie ersetzt das Ziel nicht")
        let leftover = await fs.data(at: record.remotePartPath)
        XCTAssertNil(leftover)

        await engine.resume(record.id)
        await engine.waitUntilIdle()
        let uploaded = await fs.data(at: "/v.bin")
        XCTAssertEqual(uploaded, data)
    }

    func testCorruptedDownloadIsDetectedAndDiscarded() async throws {
        let fs = InMemoryFileSystem()
        let data = randomData(30_000)
        await fs.addFile("/c.bin", data: data)
        await fs.setCorruptNextTransfer(true)
        let local = dir.appendingPathComponent("c.bin")
        try Data("vorher".utf8).write(to: local)
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/c.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        let failed = await state(engine, record.id)?.state
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(try Data(contentsOf: local), Data("vorher".utf8), "Die vorhandene Datei bleibt erhalten")
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path + TransferEngine.partSuffix))

        await engine.resume(record.id)
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), data)
    }

    func testTruncatedUploadIsDetectedBySizeEvenWithoutChecksum() async throws {
        let fs = InMemoryFileSystem()
        await fs.setDropTailBytes(100)
        let (engine, record, _) = try await upload(fs, randomData(30_000), mode: .off)
        let failed = await state(engine, record.id)?.state
        XCTAssertEqual(failed, .failed)
        let visible = await fs.data(at: "/v.bin")
        XCTAssertNil(visible)
        let calls = await fs.checksumCalls
        XCTAssertEqual(calls, 0, "„Nur Größe“ fragt keine Prüfsumme ab")
    }

    func testFullVerificationReadsBackWhenServerHasNoChecksum() async throws {
        let fs = InMemoryFileSystem()
        await fs.setProvidesChecksum(false)
        // Ohne Prüfsumme vom Server bleibt der Fehler in der Standardeinstellung unentdeckt …
        await fs.setCorruptNextTransfer(true)
        let (lenient, first, _) = try await upload(fs, randomData(30_000), to: "/a.bin")
        let lenientState = await state(lenient, first.id)?.state
        XCTAssertEqual(lenientState, .completed)
        // … mit „Immer Prüfsumme“ wird die Datei zurückgelesen und der Fehler gefunden.
        await fs.setCorruptNextTransfer(true)
        let (strict, second, _) = try await upload(fs, randomData(30_000), to: "/b.bin", mode: .full)
        let strictState = await state(strict, second.id)?.state
        XCTAssertEqual(strictState, .failed)
        let visible = await fs.data(at: "/b.bin")
        XCTAssertNil(visible)
    }

    func testFileChangedDuringUploadIsRejected() async throws {
        let fs = InMemoryFileSystem()
        await fs.setProvidesChecksum(false)
        await fs.setChunkDelay(.milliseconds(5))
        let local = dir.appendingPathComponent("live.bin")
        try randomData(40_000).write(to: local)
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: "/live.bin")
        await engine.enqueue([record])
        try await Task.sleep(for: .milliseconds(15))
        try randomData(40_000).write(to: local)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: local.path)
        await engine.waitUntilIdle()
        let result = await state(engine, record.id)
        XCTAssertEqual(result?.state, .failed)
        XCTAssertEqual(result?.errorMessage, DodoError.sourceChanged(local.path).fullMessage)
        let visible = await fs.data(at: "/live.bin")
        XCTAssertNil(visible)
    }

    func testCancelledUploadRemovesPartFileOnServer() async throws {
        let fs = InMemoryFileSystem()
        await fs.setFailAfterBytes(8_192)
        let (engine, record, _) = try await upload(fs, randomData(40_000))
        let partial = await fs.data(at: record.remotePartPath)
        XCTAssertNotNil(partial)
        await engine.cancel(record.id)
        let deadline = Date().addingTimeInterval(2)
        while await fs.data(at: record.remotePartPath) != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let names = try await fs.list("/").map(\.name)
        XCTAssertEqual(names, [])
    }

    func testChecksumHelpers() throws {
        let file = dir.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try FileChecksum.hash(of: file, algorithm: .sha256),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try FileChecksum.hash(of: file, algorithm: .md5), "900150983cd24fb0d6963f7d28e17f72")
        let line = "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD  /tmp/abc.txt\n"
        XCTAssertEqual(FileChecksum.parseSHA256Output(line)?.hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertNil(FileChecksum.parseSHA256Output("sha256sum: datei: No such file or directory"))
        XCTAssertEqual(FileChecksum.sha256Command(for: "/a/it's.txt"),
                       "sha256sum -- '/a/it'\\''s.txt' 2>/dev/null || shasum -a 256 -- '/a/it'\\''s.txt' 2>/dev/null")
        XCTAssertEqual(FileChecksum.fromS3(etag: "\"900150983cd24fb0d6963f7d28e17f72\"", encryption: nil, customerAlgorithm: nil)?.algorithm, .md5)
        XCTAssertNil(FileChecksum.fromS3(etag: "\"900150983cd24fb0d6963f7d28e17f72-3\"", encryption: nil, customerAlgorithm: nil))
        XCTAssertNil(FileChecksum.fromS3(etag: "\"900150983cd24fb0d6963f7d28e17f72\"", encryption: "aws:kms", customerAlgorithm: nil))
    }

    /// Viele Dateien in denselben Ordner: Der Zielordner wird einmal aufgelistet, nicht je Datei befragt.
    func testUploadsShareOneDirectoryListing() async throws {
        let fs = InMemoryFileSystem()
        try await fs.createDirectory("/site")
        await fs.addFile("/site/f0.bin", data: Data("alt".utf8))
        var records: [TransferRecord] = []
        var contents: [String: Data] = [:]
        for index in 0..<20 {
            let url = dir.appendingPathComponent("f\(index).bin")
            let data = randomData(500 + index)
            try data.write(to: url)
            contents["/site/f\(index).bin"] = data
            contents["/site/neu/f\(index).bin"] = data
            records.append(TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: url.path, remotePath: "/site/f\(index).bin"))
            records.append(TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: url.path, remotePath: "/site/neu/f\(index).bin"))
        }
        let engine = makeEngine(fs, limit: 4)
        await engine.enqueue(records)
        await engine.waitUntilIdle()

        for (path, data) in contents {
            let stored = await fs.data(at: path)
            XCTAssertEqual(stored, data, path)
        }
        let leftovers = try await fs.list("/site").filter { $0.name.hasSuffix(".dodopart") }
        XCTAssertTrue(leftovers.isEmpty)
        let lists = await fs.listCalls
        XCTAssertLessThanOrEqual(lists, 4, "je Zielordner eine Auflistung (plus die Kontrolle in diesem Test)")
    }

    /// Dieselbe Datei zweimal nacheinander in einer Warteschlange: Der zweite Upload kennt die erste Fassung.
    func testSecondUploadToSameNameReplacesFirst() async throws {
        let fs = InMemoryFileSystem()
        try await fs.createDirectory("/site")
        let first = dir.appendingPathComponent("a.txt"), second = dir.appendingPathComponent("b.txt")
        try Data("erste".utf8).write(to: first)
        try Data("zweite Fassung".utf8).write(to: second)
        let engine = makeEngine(fs, limit: 1)
        await engine.enqueue([
            TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: first.path, remotePath: "/site/ziel.txt"),
            TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: second.path, remotePath: "/site/ziel.txt"),
        ])
        await engine.waitUntilIdle()
        let stored = await fs.data(at: "/site/ziel.txt")
        XCTAssertEqual(stored, Data("zweite Fassung".utf8))
        let states = await engine.snapshot().map(\.record.state)
        XCTAssertEqual(states, [.completed, .completed])
    }

    // MARK: Datensicherheit (Dezember 2026)

    /// SFTP benennt nicht auf vorhandene Namen um. Bricht die Verbindung zwischen den Schritten ab, darf die alte
    /// Datei nicht verloren sein.
    func testReplacingOnServerNeverLeavesNoCopy() async throws {
        let fs = InMemoryFileSystem()
        let old = Data("alt".utf8)
        await fs.addFile("/site/v.txt", data: old)
        await fs.addFile("/site/v.txt.part", data: Data("neu".utf8))
        await fs.setFailRenamesTo(["/site/v.txt"])
        do {
            try await fs.replaceFile("/site/v.txt", with: "/site/v.txt.part")
            XCTFail("Abbruch erwartet")
        } catch {}
        let restored = await fs.data(at: "/site/v.txt")
        XCTAssertEqual(restored, old, "Alte Datei wieder an ihrem Platz")
        let names = try await fs.list("/site").map(\.name).sorted()
        XCTAssertEqual(names, ["v.txt", "v.txt.part"])

        // Gelingt auch das Zurückbenennen nicht (Verbindung weg), liegen beide Fassungen noch auf dem Server.
        await fs.addFile("/site/w.txt", data: old)
        await fs.addFile("/site/w.txt.part", data: Data("neu".utf8))
        await fs.setFailRenamesTo(["/site/w.txt"])
        let realFS = fs
        let flaky = FlakyRestore(base: realFS)
        do { try await flaky.replaceFile("/site/w.txt", with: "/site/w.txt.part"); XCTFail() } catch {}
        let both = try await fs.list("/site").map(\.name).filter { $0.hasPrefix("w.txt") }
        XCTAssertEqual(both.count, 2, "\(both)")
        let backup = try XCTUnwrap(both.first { $0.hasSuffix(".bak.dodopart") })
        let saved = await fs.data(at: "/site/" + backup)
        XCTAssertEqual(saved, old)

        let swapped = try await fs.replaceFile("/site/v.txt", with: "/site/v.txt.part")
        XCTAssertTrue(swapped)
        let replaced = await fs.data(at: "/site/v.txt")
        XCTAssertEqual(replaced, Data("neu".utf8))
        let left = try await fs.list("/site").map(\.name).filter { $0.hasPrefix("v.txt") }
        XCTAssertEqual(left, ["v.txt"], "Keine Sicherung bleibt liegen")
    }

    /// Wiederholte Uploads auf einen Server, der nicht überschreibend umbenennt, gehen alle über den Umweg.
    func testRepeatedReplacingUploadsKeepEveryOriginalUntilTheEnd() async throws {
        let fs = InMemoryFileSystem()
        try await fs.createDirectory("/w")
        let engine = makeEngine(fs, limit: 1)
        var records: [TransferRecord] = []
        for index in 0..<3 {
            await fs.addFile("/w/\(index).txt", data: Data("alt".utf8))
            let local = dir.appendingPathComponent("\(index).txt")
            try Data("neu \(index)".utf8).write(to: local)
            records.append(TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: local.path, remotePath: "/w/\(index).txt"))
        }
        await engine.enqueue(records)
        await engine.waitUntilIdle()
        for index in 0..<3 {
            let data = await fs.data(at: "/w/\(index).txt")
            XCTAssertEqual(data, Data("neu \(index)".utf8))
        }
        let names = try await fs.list("/w").map(\.name).sorted()
        XCTAssertEqual(names, ["0.txt", "1.txt", "2.txt"])
    }

    /// Voller Datenträger auf dem Server mitten im Upload: Das Original bleibt, keine halbe Datei unter dem Namen.
    func testFullDiskDuringUploadKeepsOriginal() async throws {
        let fs = InMemoryFileSystem()
        let old = Data("Original".utf8)
        await fs.addFile("/v.bin", data: old)
        await fs.setFailure(.generic("No space left on device"))
        await fs.setFailAfterBytes(4_096)
        let (engine, record, _) = try await upload(fs, randomData(30_000))
        let result = await state(engine, record.id)
        XCTAssertEqual(result?.state, .failed)
        XCTAssertTrue(result?.errorMessage?.contains("No space") == true)
        let kept = await fs.data(at: "/v.bin")
        XCTAssertEqual(kept, old)
    }

    /// Voller Datenträger auf dem Mac mitten im Download: Die vorhandene lokale Datei bleibt unverändert.
    func testFullDiskDuringDownloadKeepsLocalOriginal() async throws {
        let fs = InMemoryFileSystem()
        let fresh = randomData(30_000)
        await fs.addFile("/d.bin", data: fresh)
        let local = dir.appendingPathComponent("d.bin")
        let old = Data("lokales Original".utf8)
        try old.write(to: local)
        await fs.setFailure(.localFile("No space left on device"))
        await fs.setFailAfterBytes(4_096)
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: local.path, remotePath: "/d.bin")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        let failed = await state(engine, record.id)?.state
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(try Data(contentsOf: local), old, "Original unter dem Namen unverändert")
        await engine.resume(record.id)
        await engine.waitUntilIdle()
        XCTAssertEqual(try Data(contentsOf: local), fresh)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path + TransferEngine.partSuffix))
    }

    /// Ein Ordner unter dem Zielnamen wird beim Herunterladen nie ersetzt.
    func testDownloadNeverReplacesFolder() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/x", data: Data("datei".utf8))
        let folder = dir.appendingPathComponent("x")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("drin".utf8).write(to: folder.appendingPathComponent("inhalt.txt"))
        let engine = makeEngine(fs)
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: folder.path, remotePath: "/x")
        await engine.enqueue([record])
        await engine.waitUntilIdle()
        let result = await state(engine, record.id)?.state
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("inhalt.txt")), Data("drin".utf8))
    }

    func testServerRootIsNeverDeleted() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/a.txt", data: Data("a".utf8))
        for path in ["/", "/.", "//"] {
            do {
                try await fs.removeRecursively(FileItem(name: "/", path: path, isDirectory: true))
                XCTFail(path)
            } catch {}
        }
        let kept = await fs.data(at: "/a.txt")
        XCTAssertNotNil(kept)
    }

    func testArchiveNamesNeverHitExistingItems() throws {
        XCTAssertEqual(LocalFileSystem.freeName("Archiv.zip", in: dir), "Archiv.zip")
        try Data().write(to: dir.appendingPathComponent("Archiv.zip"))
        try Data().write(to: dir.appendingPathComponent("Archiv 2.zip"))
        XCTAssertEqual(LocalFileSystem.freeName("Archiv.zip", in: dir), "Archiv 3.zip")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("fotos"), withIntermediateDirectories: true)
        XCTAssertEqual(LocalFileSystem.freeName("fotos", in: dir), "fotos 2")
    }
}

/// Wie das Dateisystem im Speicher, nur scheitert jedes Zurückbenennen aus einer Sicherung (Verbindung weg).
final class FlakyRestore: RemoteFileSystem, @unchecked Sendable {
    let base: InMemoryFileSystem
    init(base: InMemoryFileSystem) { self.base = base }
    var isEncrypted: Bool { true }
    func homeDirectory() async throws -> String { "/" }
    func list(_ path: String) async throws -> [FileItem] { try await base.list(path) }
    func stat(_ path: String) async throws -> FileItem { try await base.stat(path) }
    func createDirectory(_ path: String) async throws { try await base.createDirectory(path) }
    func removeFile(_ path: String) async throws { try await base.removeFile(path) }
    func removeDirectory(_ path: String) async throws { try await base.removeDirectory(path) }
    func rename(from: String, to: String) async throws {
        if from.hasSuffix(".bak.dodopart") { throw DodoError.connectionLost }
        try await base.rename(from: from, to: to)
    }
    func setPermissions(_ path: String, mode: UInt16) async throws {}
    func setModificationDate(_ path: String, date: Date) async throws {}
    func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {}
    func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {}
    func disconnect() async {}
}
