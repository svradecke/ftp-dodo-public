import XCTest
import DodoCore
import DodoConnect
@testable import DodoTransfer

/// R1: Bearbeiten ohne fremde Änderungen auf dem Server zu überschreiben.
final class RemoteEditGuardTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func baseline(_ fs: InMemoryFileSystem, _ path: String) async throws -> RemoteEditGuard.Snapshot {
        let snapshot = try await RemoteEditGuard.currentSnapshot(fs, path: path)
        return try XCTUnwrap(snapshot)
    }

    func testUnchangedFileMayBeWrittenBack() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/site/index.html", data: Data("alt".utf8), modified: t0)
        let base = try await baseline(fs, "/site/index.html")
        let verdict = await RemoteEditGuard.check(fs, path: "/site/index.html", baseline: base)
        XCTAssertEqual(verdict, .unchanged)
    }

    func testForeignChangeOfContentIsDetected() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/a.txt", data: Data("alt".utf8), modified: t0)
        let base = try await baseline(fs, "/a.txt")
        await fs.addFile("/a.txt", data: Data("von jemand anderem".utf8), modified: t0.addingTimeInterval(60))
        let verdict = await RemoteEditGuard.check(fs, path: "/a.txt", baseline: base)
        guard case .changed(let now) = verdict else { return XCTFail("erwartet: geändert, war \(verdict)") }
        XCTAssertEqual(now.size, 18)
    }

    func testSameSizeButNewerDateIsDetected() async throws {
        let fs = InMemoryFileSystem()
        await fs.addFile("/a.txt", data: Data("abc".utf8), modified: t0)
        let base = try await baseline(fs, "/a.txt")
        await fs.addFile("/a.txt", data: Data("xyz".utf8), modified: t0.addingTimeInterval(30))
        let verdict = await RemoteEditGuard.check(fs, path: "/a.txt", baseline: base)
        XCTAssertNotEqual(verdict, .unchanged)
    }

    func testRoundingWithinToleranceIsNotAChange() {
        let base = RemoteEditGuard.Snapshot(size: 3, modified: t0)
        XCTAssertEqual(RemoteEditGuard.compare(baseline: base, current: .init(size: 3, modified: t0.addingTimeInterval(1.2))), .unchanged)
        XCTAssertEqual(RemoteEditGuard.compare(baseline: base, current: .init(size: 3, modified: nil)), .unchanged,
                       "Ohne Datum entscheidet die Größe")
        XCTAssertEqual(RemoteEditGuard.compare(baseline: base, current: .init(size: 4, modified: nil)), .changed(.init(size: 4, modified: nil)))
    }

    func testDeletedFileIsReportedAsGone() async throws {
        let fs = InMemoryFileSystem()
        let base = RemoteEditGuard.Snapshot(size: 3, modified: t0)
        let verdict = await RemoteEditGuard.check(fs, path: "/fehlt.txt", baseline: base)
        XCTAssertEqual(verdict, .gone)
    }
}
