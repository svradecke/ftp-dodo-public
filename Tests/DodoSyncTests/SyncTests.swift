import XCTest
import DodoCore
import DodoConnect
import DodoTransfer
@testable import DodoSync

final class SyncPlannerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func file(_ path: String, _ size: Int64 = 10, _ offset: TimeInterval = 0) -> SyncEntry {
        SyncEntry(relativePath: path, size: size, modified: t0.addingTimeInterval(offset))
    }
    func ops(_ actions: [SyncAction]) -> [String] { actions.map { "\($0.operation.rawValue):\($0.relativePath)" } }

    func testIdenticalTreesNeedNothing() {
        let entries = [file("a.txt"), SyncEntry(relativePath: "dir", isDirectory: true), file("dir/b.txt")]
        for mode in SyncMode.allCases {
            XCTAssertTrue(SyncPlanner.plan(local: entries, remote: entries, options: SyncOptions(mode: mode)).isEmpty)
        }
    }

    func testTimestampToleranceAndSizeChange() {
        let options = SyncOptions(mode: .upload)
        XCTAssertTrue(SyncPlanner.plan(local: [file("a", 10, 1.5)], remote: [file("a", 10, 0)], options: options).isEmpty)
        XCTAssertEqual(ops(SyncPlanner.plan(local: [file("a", 10, 60)], remote: [file("a", 10, 0)], options: options)), ["upload:a"])
        let sizeOnly = SyncPlanner.plan(local: [file("a", 11, 0)], remote: [file("a", 10, 0)], options: options)
        XCTAssertEqual(sizeOnly.first?.reason, .sizeDiffers)
    }

    /// Server ohne übernommenes Änderungsdatum (FTP, WebDAV, S3): Eine frisch hochgeladene Datei trägt die Uhrzeit
    /// des Uploads und darf beim nächsten Abgleich nicht als „neuer“ oder als Konflikt erscheinen.
    func testSameSizeIsEqualWhenDatesAreNotComparable() {
        let local = [file("a", 10, 0)], remote = [file("a", 10, 5000)]
        XCTAssertEqual(SyncPlanner.plan(local: local, remote: remote, options: SyncOptions(mode: .upload)).first?.operation, .conflict)
        for mode in SyncMode.allCases {
            XCTAssertTrue(SyncPlanner.plan(local: local, remote: remote, options: SyncOptions(mode: mode, datesComparable: false)).isEmpty)
        }
        let changed = SyncPlanner.plan(local: [file("a", 11, 9000)], remote: remote, options: SyncOptions(mode: .upload, datesComparable: false))
        XCTAssertEqual(changed.first?.operation, .upload, "Andere Größe wird weiterhin übertragen")
    }

    func testMirrorUpload() {
        let local = [file("new.txt"), file("changed.txt", 20, 100), file("same.txt")]
        let remote = [file("changed.txt", 10, 0), file("same.txt"), file("orphan.txt")]
        XCTAssertEqual(ops(SyncPlanner.plan(local: local, remote: remote, options: SyncOptions(mode: .upload))),
                       ["upload:changed.txt", "upload:new.txt"], "Ohne Löschoption bleibt Verwaistes unangetastet")
        XCTAssertEqual(ops(SyncPlanner.plan(local: local, remote: remote, options: SyncOptions(mode: .upload, deleteOrphans: true))),
                       ["upload:changed.txt", "upload:new.txt", "deleteRemote:orphan.txt"])
    }

    /// R2: Leere Quelle (falscher Ordner, Laufwerk fehlt) – Löschen wird gar nicht angeboten.
    func testEmptySourceNeverOffersDeletion() {
        let remote = [file("a.txt"), file("b.txt"), SyncEntry(relativePath: "dir", isDirectory: true), file("dir/c.txt")]
        let up = SyncOptions(mode: .upload, deleteOrphans: true)
        XCTAssertTrue(SyncPlanner.plan(local: [], remote: remote, options: up).isEmpty)
        XCTAssertTrue(SyncPlanner.deletionBlockedBecauseSourceIsEmpty(local: [], remote: remote, options: up))
        // Nur ausgeschlossene Dateien zählen als leer.
        XCTAssertTrue(SyncPlanner.plan(local: [file(".DS_Store")], remote: remote, options: up).isEmpty)
        let down = SyncOptions(mode: .download, deleteOrphans: true)
        XCTAssertTrue(SyncPlanner.plan(local: remote, remote: [], options: down).isEmpty)
        XCTAssertTrue(SyncPlanner.deletionBlockedBecauseSourceIsEmpty(local: remote, remote: [], options: down))
        // Beide leer, ohne Löschoption und Zwei-Wege: kein Hinweis.
        XCTAssertFalse(SyncPlanner.deletionBlockedBecauseSourceIsEmpty(local: [], remote: [], options: up))
        XCTAssertFalse(SyncPlanner.deletionBlockedBecauseSourceIsEmpty(local: [], remote: remote, options: SyncOptions(mode: .upload)))
        // Eine Datei in der Quelle genügt: dann wird normal gespiegelt.
        XCTAssertEqual(ops(SyncPlanner.plan(local: [file("a.txt")], remote: remote, options: up)),
                       ["deleteRemote:b.txt", "deleteRemote:dir"])
    }

    func testDeletionSummaryCountsFolderContentsAndShare() {
        let remote = [file("keep.txt"), file("x.txt"), SyncEntry(relativePath: "dir", isDirectory: true), file("dir/1"), file("dir/2")]
        let local = [file("keep.txt")]
        let options = SyncOptions(mode: .upload, deleteOrphans: true)
        let actions = SyncPlanner.plan(local: local, remote: remote, options: options)
        let summary = SyncPlanner.deletionSummary(of: actions, destination: remote)!
        XCTAssertEqual(summary.items, 4, "x.txt, dir, dir/1, dir/2")
        XCTAssertEqual(summary.destinationItems, 5)
        XCTAssertTrue(summary.isLarge)
        XCTAssertTrue(summary.onServer)
        XCTAssertEqual(summary.names, ["dir/", "x.txt"])
        // Abgewählte Löschungen zählen nicht.
        var off = actions; for i in off.indices { off[i].isEnabled = false }
        XCTAssertNil(SyncPlanner.deletionSummary(of: off, destination: remote))
        // Ein kleiner Anteil ist nicht „groß“.
        let more = remote + [file("y.txt")]
        let small = SyncPlanner.deletionSummary(of: SyncPlanner.plan(local: remote.filter { $0.relativePath != "x.txt" }, remote: more, options: options), destination: more)!
        XCTAssertEqual(small.items, 2); XCTAssertFalse(small.isLarge)
    }

    func testMirrorDownloadIsSymmetric() {
        let local = [file("orphan.txt"), file("changed.txt", 10, 0)]
        let remote = [file("changed.txt", 20, 100), file("new.txt")]
        XCTAssertEqual(ops(SyncPlanner.plan(local: local, remote: remote, options: SyncOptions(mode: .download, deleteOrphans: true))),
                       ["download:changed.txt", "download:new.txt", "deleteLocal:orphan.txt"])
    }

    func testDestinationNewerIsAConflictNotAnOverwrite() {
        let actions = SyncPlanner.plan(local: [file("a", 10, 0)], remote: [file("a", 12, 500)], options: SyncOptions(mode: .upload))
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions[0].operation, .conflict)
        XCTAssertEqual(actions[0].reason, .destinationNewer)
        XCTAssertEqual(actions[0].resolution, .skip, "Standard bei Konflikten: nichts überschreiben")
        XCTAssertEqual(actions[0].conflictSource, .local)
    }

    func testTwoWayNewerWinsAndUndecidableIsConflict() {
        let local = [file("l-newer", 5, 100), file("r-newer", 5, 0), file("clash", 5, 0), file("only-l")]
        let remote = [file("l-newer", 6, 0), file("r-newer", 6, 100), file("clash", 6, 0), file("only-r")]
        let actions = SyncPlanner.plan(local: local, remote: remote, options: SyncOptions(mode: .twoWay, deleteOrphans: true))
        XCTAssertEqual(Set(ops(actions)), ["upload:l-newer", "download:r-newer", "conflict:clash", "upload:only-l", "download:only-r"])
        XCTAssertFalse(actions.contains { $0.operation == .deleteLocal || $0.operation == .deleteRemote },
                       "Beidseitige Synchronisation löscht nie")
    }

    func testDirectoriesAndOrphanFolders() {
        let dir = SyncEntry(relativePath: "old", isDirectory: true)
        let remote = [dir, file("old/a.txt"), file("old/sub/b.txt"), SyncEntry(relativePath: "old/sub", isDirectory: true)]
        let actions = SyncPlanner.plan(local: [file("keep.txt")], remote: remote + [file("keep.txt")],
                                       options: SyncOptions(mode: .upload, deleteOrphans: true))
        XCTAssertEqual(ops(actions), ["deleteRemote:old"], "Ein Löschschritt für den ganzen Ordner")

        let local = [SyncEntry(relativePath: "empty", isDirectory: true), SyncEntry(relativePath: "full", isDirectory: true), file("full/x")]
        XCTAssertEqual(ops(SyncPlanner.plan(local: local, remote: [], options: SyncOptions(mode: .upload))),
                       ["upload:empty", "upload:full/x"], "Leere Ordner werden angelegt, volle entstehen mit ihren Dateien")
    }

    func testFileVersusDirectoryIsConflict() {
        let actions = SyncPlanner.plan(local: [file("x")], remote: [SyncEntry(relativePath: "x", isDirectory: true)],
                                       options: SyncOptions(mode: .twoWay))
        XCTAssertEqual(ops(actions), ["conflict:x"])
    }

    func testExcludesAndHiddenFiles() {
        let local = [file(".DS_Store"), file("a/.DS_Store"), file("cache.tmp"), file(".env"), file("ok.txt")]
        var options = SyncOptions(mode: .upload, excludePatterns: [".DS_Store", "*.tmp"])
        XCTAssertEqual(ops(SyncPlanner.plan(local: local, remote: [], options: options)), ["upload:.env", "upload:ok.txt"])
        options.includeHidden = false
        XCTAssertEqual(ops(SyncPlanner.plan(local: local, remote: [], options: options)), ["upload:ok.txt"])
    }

    func testConflictResolutions() {
        L10n.override = .german
        defer { L10n.override = nil }
        let now = Date(timeIntervalSince1970: 1_794_873_600) // 2026-11-17 UTC
        var action = SyncAction(relativePath: "docs/a.txt", operation: .conflict, reason: .destinationNewer,
                                local: file("docs/a.txt"), remote: file("docs/a.txt", 12), conflictSource: .local)
        let remoteNames: Set = ["docs/a.txt", "docs/a (Konflikt 2026-11-17).txt"]
        func steps() -> [SyncStep] { SyncPlanner.steps(for: action, existingLocal: ["docs/a.txt"], existingRemote: remoteNames, now: now) }

        XCTAssertEqual(steps(), [], "skip")
        action.resolution = .overwrite
        XCTAssertEqual(steps(), [.upload(relativePath: "docs/a.txt", as: "docs/a.txt")])
        action.resolution = .rename
        XCTAssertEqual(steps(), [.renameRemote(from: "docs/a.txt", to: "docs/a (Konflikt 2026-11-17 2).txt"),
                                 .upload(relativePath: "docs/a.txt", as: "docs/a.txt")])
        action.resolution = .keepBoth
        XCTAssertEqual(steps(), [.upload(relativePath: "docs/a.txt", as: "docs/a (Konflikt 2026-11-17 2).txt")])

        action.conflictSource = .remote
        XCTAssertEqual(steps(), [.download(relativePath: "docs/a.txt", as: "docs/a (Konflikt 2026-11-17).txt")],
                       "Andere Richtung prüft die lokalen Namen")
        action.isEnabled = false
        XCTAssertEqual(steps(), [], "Abgewählte Aktionen tun nichts")
    }

    func testConflictNameWithoutExtension() {
        L10n.override = .english
        defer { L10n.override = nil }
        let now = Date(timeIntervalSince1970: 1_794_873_600)
        XCTAssertEqual(SyncPlanner.conflictName(for: "Makefile", existing: [], now: now), "Makefile (conflict 2026-11-17)")
    }
}

final class SyncRunnerTests: XCTestCase {
    func testPreviewAndExecuteEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("css"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = Date(timeIntervalSinceNow: -3600)
        try Data("lokal neu".utf8).write(to: dir.appendingPathComponent("index.html"))
        try Data("css".utf8).write(to: dir.appendingPathComponent("css/main.css"))
        try Data("lokale Fassung".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: dir.appendingPathComponent("notes.txt").path)

        let fs = InMemoryFileSystem()
        await fs.addFile("/www/index.html", data: Data("alt".utf8), modified: old)
        await fs.addFile("/www/notes.txt", data: Data("neuere Server-Fassung".utf8), modified: Date())
        await fs.addFile("/www/legacy/old.php", data: Data("x".utf8), modified: old)

        var actions = try await SyncRunner.preview(fs: fs, localRoot: dir, remoteRoot: "/www",
                                                   options: SyncOptions(mode: .upload, deleteOrphans: true))
        XCTAssertEqual(actions.map { "\($0.operation.rawValue):\($0.relativePath)" },
                       ["upload:css/main.css", "upload:index.html", "deleteRemote:legacy", "conflict:notes.txt"])
        let untouched = await fs.data(at: "/www/index.html")
        XCTAssertEqual(untouched, Data("alt".utf8), "Die Vorschau ändert nichts")

        let index = try XCTUnwrap(actions.firstIndex { $0.operation == .conflict })
        actions[index].resolution = .rename

        let engine = TransferEngine(store: nil) { _ in fs }
        let summary = try await SyncRunner.execute(actions, fs: fs, localRoot: dir, remoteRoot: "/www", bookmarkID: UUID(), engine: engine)
        await engine.waitUntilIdle()
        XCTAssertEqual(summary, SyncRunner.Summary(transfers: 3, deletions: 1, renames: 1, skipped: 0))

        let remotePaths = await fs.nodes.keys.filter { $0.hasPrefix("/www/") }.sorted()
        XCTAssertEqual(remotePaths.count, 5)
        XCTAssertFalse(remotePaths.contains { $0.contains("legacy") })
        let backup = try XCTUnwrap(remotePaths.first { $0.contains("notes (") })
        let backupData = await fs.data(at: backup)
        XCTAssertEqual(backupData, Data("neuere Server-Fassung".utf8), "Umbenannte Fassung bleibt erhalten")
        let notes = await fs.data(at: "/www/notes.txt")
        XCTAssertEqual(notes, Data("lokale Fassung".utf8))

        // Zweiter Lauf: bis auf die bewusst behaltene Sicherungskopie ist alles synchron.
        let second = try await SyncRunner.preview(fs: fs, localRoot: dir, remoteRoot: "/www", options: SyncOptions(mode: .upload))
        XCTAssertTrue(second.isEmpty, "Nach der Synchronisation gibt es nichts mehr zu tun: \(second)")
    }
}
