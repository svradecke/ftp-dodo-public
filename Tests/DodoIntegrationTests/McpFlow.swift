import XCTest
import DodoCore
import DodoConnect
@testable import DodoMCP

/// Die Befehle der MCP-Schnittstelle gegen einen echten Server – Teil des gemeinsamen Prüfablaufs, weil sich
/// Auflistungen, fehlende Einträge und Umbenennen je Protokoll anders verhalten.
func assertMcp(_ fs: RemoteFileSystem, base: String, dir: URL, file: StaticString = #filePath, line: UInt = #line) async throws {
    let root = base + "/mcp"
    try await fs.createDirectories(root)
    let folder = dir.appendingPathComponent("mcp-local")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("web/css"), withIntermediateDirectories: true)
    try Data("<h1>Dodo</h1>".utf8).write(to: folder.appendingPathComponent("web/index.html"))
    try Data("body{}".utf8).write(to: folder.appendingPathComponent("web/css/main.css"))
    let local = try XCTUnwrap(McpLocalFolderPolicy.resolve(folder.path))

    let db = try DodoDatabase()
    let bookmark = Bookmark(name: "Test", host: "127.0.0.1")
    try db.save(bookmark)
    try db.setMcpEnabled(true)
    try db.save(McpGrant(bookmarkID: bookmark.id, access: .write, remoteRoot: root, localFolders: [local]))
    // Dieselbe Verbindung für alle Aufrufe; geschlossen wird sie vom Prüfablauf.
    let toolbox = McpToolbox(db: db) { _ in fs }

    @discardableResult
    func call(_ tool: String, _ arguments: [String: JSONValue], failing: Bool = false, line: UInt = #line) async -> JSONValue {
        var arguments = arguments
        if tool != "sync_apply" { arguments["bookmark"] = "Test" }
        let (value, isError) = await toolbox.call(tool, arguments: arguments)
        XCTAssertEqual(isError, failing, "\(tool): \(String(decoding: value.serialized(), as: UTF8.self))", file: file, line: line)
        return value
    }
    func count(_ value: JSONValue, _ key: String) -> Int { value[key]?.arrayValue?.count ?? -1 }

    let uploaded = await call("upload", ["local_paths": [.string(local + "/web")]])
    XCTAssertEqual(count(uploaded, "transferred"), 2, file: file, line: line)
    let again = await call("upload", ["local_paths": [.string(local + "/web")]])
    XCTAssertEqual(again["skipped_count"], 2, "Vorhandenes bleibt ohne overwrite", file: file, line: line)

    let listed = await call("list_directory", ["path": "web"])
    XCTAssertEqual(listed["total"], 2, file: file, line: line)
    let found = await call("search", ["pattern": "*.css"])
    XCTAssertEqual(found["matches"]?.arrayValue?.first?["path"], "web/css/main.css", file: file, line: line)
    await call("stat", ["path": "web/missing"], failing: true)

    let read = await call("read_file", ["path": "web/index.html"])
    XCTAssertEqual(read["content"], "<h1>Dodo</h1>", file: file, line: line)
    await call("write_file", ["path": "web/index.html", "content": "neu"], failing: true)
    await call("write_file", ["path": "web/index.html", "content": "<h1>neu</h1>", "expected_sha256": read["sha256"] ?? ""])
    await call("create_directory", ["path": "web/a/b"])
    await call("write_file", ["path": "web/a/b/Grüße (1).txt", "content": "ä"])
    await call("rename", ["from": "web/a/b/Grüße (1).txt", "to": "web/a/gruss.txt"])
    await call("rename", ["from": "web/a/gruss.txt", "to": "web/index.html"], failing: true)

    let differs = await call("verify", ["local_path": .string(local + "/web/index.html"), "remote_path": "web/index.html"])
    XCTAssertEqual(differs["identical"], false, file: file, line: line)
    let same = await call("verify", ["local_path": .string(local + "/web/css/main.css"), "remote_path": "web/css/main.css"])
    XCTAssertEqual(same["identical"], true, file: file, line: line)

    try FileManager.default.createDirectory(atPath: local + "/copy", withIntermediateDirectories: true)
    let downloaded = await call("download", ["remote_paths": ["web"], "local_directory": .string(local + "/copy")])
    XCTAssertEqual(count(downloaded, "transferred"), 3, file: file, line: line)
    XCTAssertEqual(try? String(contentsOfFile: local + "/copy/web/a/gruss.txt", encoding: .utf8), "ä", file: file, line: line)

    try FileManager.default.createDirectory(atPath: local + "/site/sub", withIntermediateDirectories: true)
    try Data("1".utf8).write(to: URL(fileURLWithPath: local + "/site/sub/one.txt"))
    let arguments: [String: JSONValue] = ["local_directory": .string(local + "/site"), "remote_directory": "web", "direction": "upload"]
    let preview = await call("compare", arguments)
    XCTAssertEqual(preview["uploads"], 1, file: file, line: line)
    let applied = await call("sync_apply", ["plan_id": preview["plan_id"] ?? ""])
    XCTAssertEqual(count(applied, "transferred"), 1, file: file, line: line)
    let second = await call("compare", arguments)
    XCTAssertEqual(second["uploads"], 0, file: file, line: line)

    let names = try await fs.walk(root).map(\.name)
    XCTAssertFalse(names.contains { $0.hasSuffix(".dodopart") }, "\(names)", file: file, line: line)
}
