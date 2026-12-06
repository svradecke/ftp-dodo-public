import XCTest
import DodoCore
import DodoConnect
@testable import DodoTransfer

final class TransferConflictsTests: XCTestCase {
    var dir: URL!
    let bookmark = UUID()

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-conflicts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func localFile(_ name: String, _ text: String, modified: Date) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    func upload(_ name: String) -> TransferRecord {
        TransferRecord(bookmarkID: bookmark, direction: .upload, localPath: dir.appendingPathComponent(name).path,
                       remotePath: "/site/\(name)", totalBytes: 0)
    }

    func testUploadFindsOnlyExistingFiles() async throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try localFile("a.txt", "neu", modified: old.addingTimeInterval(3600))
        try localFile("b.txt", "frisch", modified: old)
        try localFile("ordner", "x", modified: old)
        let fs = InMemoryFileSystem()
        try await fs.createDirectory("/site")
        await fs.addFile("/site/a.txt", data: Data("alt-alt".utf8), modified: old)
        try await fs.createDirectory("/site/ordner")

        let records = [upload("a.txt"), upload("b.txt"), upload("ordner")]
        let conflicts = await TransferConflicts.find(records, fs: fs)

        XCTAssertEqual(conflicts.map(\.record.id), [records[0].id], "nur die vorhandene Datei, nicht der Ordner und nicht das Neue")
        XCTAssertEqual(conflicts[0].sourceSize, 3)
        XCTAssertEqual(conflicts[0].targetSize, 7)
        XCTAssertTrue(conflicts[0].sourceIsNewer)
        XCTAssertFalse(conflicts[0].isIdentical)
    }

    func testMissingTargetFolderMeansNoConflict() async throws {
        try localFile("a.txt", "x", modified: Date())
        let conflicts = await TransferConflicts.find([upload("a.txt")], fs: InMemoryFileSystem())
        XCTAssertTrue(conflicts.isEmpty)
    }

    func testDownloadFindsExistingLocalFile() async throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try localFile("vorhanden.txt", "lokal", modified: old.addingTimeInterval(86_400))
        let fs = InMemoryFileSystem()
        await fs.addFile("/vorhanden.txt", data: Data("server!".utf8), modified: old)
        await fs.addFile("/neu.txt", data: Data("n".utf8), modified: old)
        let records = ["vorhanden.txt", "neu.txt"].map {
            TransferRecord(bookmarkID: bookmark, direction: .download, localPath: dir.appendingPathComponent($0).path,
                           remotePath: "/\($0)", totalBytes: 1)
        }
        let conflicts = await TransferConflicts.find(records, fs: fs)

        XCTAssertEqual(conflicts.map(\.record.id), [records[0].id])
        XCTAssertEqual(conflicts[0].sourceSize, 7)
        XCTAssertEqual(conflicts[0].targetSize, 5)
        XCTAssertFalse(conflicts[0].sourceIsNewer, "die lokale Datei ist neuer als die auf dem Server")
    }

    func testPolicyDecisions() {
        let now = Date()
        func conflict(sourceSize: Int64 = 5, source: Date?, targetSize: Int64 = 5, target: Date?) -> TransferConflict {
            TransferConflict(record: upload("x"), sourceSize: sourceSize, sourceModified: source, targetSize: targetSize, targetModified: target)
        }
        let identical = conflict(source: now, target: now.addingTimeInterval(1))
        let newer = conflict(source: now, target: now.addingTimeInterval(-600))
        let older = conflict(source: now.addingTimeInterval(-600), target: now)
        let unknown = conflict(source: now, target: nil)
        let sameDateOtherSize = conflict(sourceSize: 9, source: now, target: now)

        XCTAssertTrue(identical.isIdentical)
        XCTAssertFalse(sameDateOtherSize.isIdentical)
        XCTAssertFalse(unknown.isIdentical)

        // Nachfragen: Identisches wird still übersprungen, alles andere braucht eine Antwort.
        XCTAssertEqual(TransferConflicts.choice(for: identical, policy: .ask), .skip)
        XCTAssertNil(TransferConflicts.choice(for: newer, policy: .ask))
        XCTAssertNil(TransferConflicts.choice(for: sameDateOtherSize, policy: .ask))

        XCTAssertEqual(TransferConflicts.choice(for: identical, policy: .replace), .replace)
        XCTAssertEqual(TransferConflicts.choice(for: newer, policy: .skip), .skip)

        // Nur neuere: ohne bekanntes Datum wird nicht überschrieben.
        XCTAssertEqual(TransferConflicts.choice(for: newer, policy: .newer), .replace)
        XCTAssertEqual(TransferConflicts.choice(for: older, policy: .newer), .skip)
        XCTAssertEqual(TransferConflicts.choice(for: identical, policy: .newer), .skip)
        XCTAssertEqual(TransferConflicts.choice(for: unknown, policy: .newer), .skip)
    }

    func testApplySkipsAndRenames() async throws {
        let fs = InMemoryFileSystem()
        try await fs.createDirectory("/site")
        await fs.addFile("/site/bild.jpg", data: Data("1".utf8))
        await fs.addFile("/site/bild 2.jpg", data: Data("2".utf8))
        let records = [upload("bild.jpg"), upload("weg.txt"), upload("bleibt.txt")]
        // Zwei Aufträge auf denselben Namen dürfen sich auch untereinander nicht überschreiben.
        var twin = upload("bild.jpg")
        twin.localPath = dir.appendingPathComponent("anders/bild.jpg").path

        let result = await TransferConflicts.apply(
            [records[0].id: .keepBoth, records[1].id: .skip, twin.id: .keepBoth], to: records + [twin], fs: fs)

        XCTAssertEqual(result.map(\.remotePath), ["/site/bild 3.jpg", "/site/bleibt.txt", "/site/bild 4.jpg"])
        XCTAssertEqual(result.map(\.id), [records[0].id, records[2].id, twin.id], "Kennungen bleiben erhalten")
    }

    func testApplyKeepsBothForDownload() async throws {
        try localFile("bericht.pdf", "alt", modified: Date())
        let record = TransferRecord(bookmarkID: bookmark, direction: .download, localPath: dir.appendingPathComponent("bericht.pdf").path,
                                    remotePath: "/bericht.pdf", totalBytes: 3)
        let result = await TransferConflicts.apply([record.id: .keepBoth], to: [record], fs: InMemoryFileSystem())
        XCTAssertEqual(result.first?.localPath, dir.appendingPathComponent("bericht 2.pdf").path)
        XCTAssertEqual(result.first?.remotePath, "/bericht.pdf")
    }

    func testFreeName() {
        let none: (String) -> Bool = { _ in false }
        XCTAssertEqual(TransferConflicts.freeName(for: "bild.jpg", isTaken: none), "bild 2.jpg")
        XCTAssertEqual(TransferConflicts.freeName(for: "archiv.tar.gz", isTaken: none), "archiv 2.tar.gz")
        XCTAssertEqual(TransferConflicts.freeName(for: "Makefile", isTaken: none), "Makefile 2")
        XCTAssertEqual(TransferConflicts.freeName(for: ".htaccess", isTaken: none), ".htaccess 2")
        XCTAssertEqual(TransferConflicts.freeName(for: "v1.2.notes.txt", isTaken: none), "v1.2.notes 2.txt")
        XCTAssertEqual(TransferConflicts.freeName(for: "a.txt") { ["a 2.txt", "a 3.txt"].contains($0) }, "a 4.txt")
    }

    /// Ende zu Ende: „Beide behalten“ lässt die vorhandene Datei unberührt und legt die neue daneben.
    func testKeepBothLeavesExistingFileUntouched() async throws {
        let fs = InMemoryFileSystem()
        try await fs.createDirectory("/site")
        await fs.addFile("/site/index.html", data: Data("alt".utf8))
        try localFile("index.html", "neuer Inhalt", modified: Date())
        let record = upload("index.html")
        let conflicts = await TransferConflicts.find([record], fs: fs)
        let planned = await TransferConflicts.apply([conflicts[0].id: .keepBoth], to: [record], fs: fs)

        let engine = TransferEngine(store: nil, defaultLimit: 2) { _ in fs }
        await engine.enqueue(planned)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await engine.snapshot().first?.record.state == .completed { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let old = await fs.data(at: "/site/index.html"), new = await fs.data(at: "/site/index 2.html")
        XCTAssertEqual(old, Data("alt".utf8))
        XCTAssertEqual(new, Data("neuer Inhalt".utf8))
    }
}
