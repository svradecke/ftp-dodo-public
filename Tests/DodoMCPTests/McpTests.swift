import XCTest
import DodoCore
import DodoConnect
import DodoTransfer
@testable import DodoMCP

final class McpTests: XCTestCase {
    var db: DodoDatabase!
    var fs: InMemoryFileSystem!
    var bookmark: Bookmark!
    var home: URL!
    var shared: URL!
    var toolbox: McpToolbox!

    override func setUp() async throws {
        L10n.override = .english
        // Unter /private/var – dort darf freigegeben werden.
        home = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-mcp-test-\(UUID().uuidString)")
        shared = home.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        shared = URL(fileURLWithPath: try XCTUnwrap(McpLocalFolderPolicy.resolve(shared.path)))
        db = try DodoDatabase()
        bookmark = Bookmark(name: "Web", host: "example.org", remoteStartPath: "/site")
        try db.save(bookmark)
        try db.setMcpEnabled(true)
        try grant(.write)
        fs = InMemoryFileSystem()
        try await fs.createDirectories("/site/sub")
        try await fs.createDirectories("/secret")
        try await put("/site/index.html", "hello")
        try await put("/site/sub/page.txt", "page")
        try await put("/site/.env", "TOKEN=1")
        try await put("/secret/key", "private")
        toolbox = makeToolbox()
    }

    override func tearDown() {
        L10n.override = nil
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    func makeToolbox(_ limits: McpLimits = McpLimits()) -> McpToolbox {
        let fs = fs!
        return McpToolbox(db: db, limits: limits) { _ in fs }
    }

    func grant(_ access: McpAccess, hidden: Bool = false) throws {
        try db.save(McpGrant(bookmarkID: bookmark.id, access: access, localFolders: [shared.path], allowHidden: hidden))
    }

    @discardableResult
    func local(_ name: String, _ text: String) throws -> URL {
        let url = shared.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func put(_ path: String, _ text: String) async throws {
        let url = home.appendingPathComponent("seed-\(UUID().uuidString)")
        try Data(text.utf8).write(to: url)
        try await fs.upload(localURL: url, to: path, resumeFrom: 0, progress: { _ in })
    }

    func content(_ path: String) async throws -> String {
        let url = home.appendingPathComponent("get-\(UUID().uuidString)")
        try await fs.download(remotePath: path, to: url, resumeFrom: 0, progress: { _ in })
        return try String(contentsOf: url, encoding: .utf8)
    }

    @discardableResult
    func ok(_ tool: String, _ arguments: [String: JSONValue] = [:], file: StaticString = #filePath,
            line: UInt = #line) async -> JSONValue {
        var arguments = arguments
        if tool != "list_bookmarks" && tool != "sync_apply" { arguments["bookmark"] = "Web" }
        let (value, isError) = await toolbox.call(tool, arguments: arguments)
        XCTAssertFalse(isError, "\(tool): \(value["error"]?.stringValue ?? "")", file: file, line: line)
        return value
    }

    @discardableResult
    func fails(_ tool: String, _ arguments: [String: JSONValue] = [:], containing text: String = "",
               file: StaticString = #filePath, line: UInt = #line) async -> String {
        var arguments = arguments
        if tool != "list_bookmarks" && tool != "sync_apply" && arguments["bookmark"] == nil { arguments["bookmark"] = "Web" }
        let (value, isError) = await toolbox.call(tool, arguments: arguments)
        let message = value["error"]?.stringValue ?? ""
        XCTAssertTrue(isError, "\(tool) should fail: \(String(decoding: value.serialized(), as: UTF8.self))", file: file, line: line)
        if !text.isEmpty { XCTAssertTrue(message.contains(text), message, file: file, line: line) }
        return message
    }

    func names(_ value: JSONValue, _ key: String = "entries") -> [String] {
        value[key]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
    }

    // MARK: Freigabe

    func testNothingWorksWithoutMasterSwitchOrGrant() async throws {
        try db.setMcpEnabled(false)
        await fails("list_bookmarks", containing: "turned off")
        await fails("list_directory", containing: "turned off")
        try db.setMcpEnabled(true)
        try grant(.off)
        let list = await ok("list_bookmarks")
        XCTAssertEqual(list["bookmarks"]?.arrayValue?.count, 0)
        await fails("list_directory", containing: "No shared bookmark")
    }

    func testRevokingTakesEffectImmediately() async throws {
        await ok("list_directory")
        try grant(.off)
        await fails("list_directory", containing: "No shared bookmark")
    }

    func testReadAccessCannotWrite() async throws {
        try grant(.read)
        let file = try local("a.txt", "a")
        await fails("upload", ["local_paths": [.string(file.path)]], containing: "read-only")
        await fails("write_file", ["path": "new.txt", "content": "x"], containing: "read-only")
        await fails("create_directory", ["path": "new"], containing: "read-only")
        await fails("rename", ["from": "index.html", "to": "x.html"], containing: "read-only")
        await fails("download", ["remote_paths": ["index.html"], "local_directory": .string(shared.path), "overwrite": true],
                    containing: "Read and write")
        let exists = await fs.exists("/site/new.txt")
        XCTAssertFalse(exists)
    }

    func testListDoesNotRevealCredentials() async throws {
        let list = await ok("list_bookmarks")
        let text = String(decoding: list.serialized(), as: UTF8.self)
        XCTAssertFalse(text.contains("example.org"))
        XCTAssertEqual(list["bookmarks"]?.arrayValue?.first?["access"], "write")
    }

    // MARK: Pfade

    func testPathsStayInsideSharedFolder() async throws {
        for path in ["..", "../secret/key", "/secret/key", "sub/../../secret/key", "/site/../secret"] {
            await fails("stat", ["path": .string(path)], containing: "outside")
        }
        await fails("stat", ["path": "a\r\nDELE x"], containing: "invalid characters")
        await fails("rename", ["from": "index.html", "to": "/secret/index.html"], containing: "outside")
        await fails("write_file", ["path": "../secret/new", "content": "x"], containing: "outside")
    }

    func testHiddenFilesNeedPermission() async throws {
        let listed = await ok("list_directory")
        XCTAssertEqual(Set(names(listed)), ["index.html", "sub"])
        await fails("read_file", ["path": ".env"], containing: "hidden")
        await fails("write_file", ["path": ".ssh/authorized_keys", "content": "x"], containing: "hidden")
        let found = await ok("search", ["pattern": "env"])
        XCTAssertEqual(names(found, "matches"), [])
        try grant(.write, hidden: true)
        let value = await ok("read_file", ["path": ".env"])
        XCTAssertEqual(value["content"], "TOKEN=1")
    }

    func testLocalPathsStayInsideSharedFolders() async throws {
        let outside = home.appendingPathComponent("outside.txt")
        try Data("x".utf8).write(to: outside)
        await fails("upload", ["local_paths": [.string(outside.path)]], containing: "not inside")
        await fails("upload", ["local_paths": [.string(shared.path + "/../outside.txt")]], containing: "..")
        await fails("upload", ["local_paths": ["relative.txt"]], containing: "full local path")
        await fails("download", ["remote_paths": ["index.html"], "local_directory": .string(home.path)], containing: "not inside")
        let hidden = try local(".env", "x")
        await fails("upload", ["local_paths": [.string(hidden.path)]], containing: "hidden")
    }

    func testLocalLinksAreNotFollowed() async throws {
        let outside = home.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("s.txt"))
        let link = shared.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        await fails("upload", ["local_paths": [.string(link.path + "/s.txt")]], containing: "link")
        await fails("download", ["remote_paths": ["index.html"], "local_directory": .string(link.path)], containing: "link")
        // Auch beim Hochladen eines ganzen Ordners bleibt die Verknüpfung außen vor.
        try local("folder/ok.txt", "ok")
        try FileManager.default.createSymbolicLink(at: shared.appendingPathComponent("folder/link"), withDestinationURL: outside)
        await ok("upload", ["local_paths": [.string(shared.path + "/folder")]])
        let leaked = await fs.exists("/site/folder/link/s.txt")
        XCTAssertFalse(leaked)
        // Eine vorbereitete Teil-Datei als Verknüpfung führt nirgendwo hin.
        try FileManager.default.createSymbolicLink(at: shared.appendingPathComponent("index.html.dodopart"),
                                                   withDestinationURL: outside.appendingPathComponent("s.txt"))
        let blocked = await ok("download", ["remote_paths": ["index.html"], "local_directory": .string(shared.path)])
        XCTAssertEqual(blocked["skipped_count"], 1)
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("s.txt"), encoding: .utf8), "secret")
    }

    func testFolderPolicy() throws {
        let userHome = FileManager.default.homeDirectoryForCurrentUser.path
        for path in ["/", "/Users", "/private", userHome, userHome + "/Library", "/System", "/Applications", "/private/etc"] {
            XCTAssertNotNil(McpLocalFolderPolicy.objection(to: path), path)
        }
        XCTAssertNotNil(McpLocalFolderPolicy.objection(to: shared.path + "/missing"))
        let hidden = shared.appendingPathComponent(".hidden")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        XCTAssertNotNil(McpLocalFolderPolicy.objection(to: hidden.path))
        XCTAssertNil(McpLocalFolderPolicy.objection(to: shared.path))
        // Eine Verknüpfung auf einen verbotenen Ordner hilft nicht.
        let link = shared.appendingPathComponent("home")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: userHome)
        XCTAssertNotNil(McpLocalFolderPolicy.objection(to: link.path))
    }

    // MARK: Aus der Sicherheitsprüfung

    /// Zeichen, die sich mit „/“ oder „.“ zu einem Zeichen verbinden, dürfen keine Prüfung aushebeln.
    func testUnicodeCannotHideSeparators() async throws {
        let prepend = "\u{600}", extend = "\u{301}"
        try grant(.write, hidden: true)
        for path in ["../\(extend)\(prepend)/..", "../\(extend)\(prepend)/../secret/key", "a\(prepend)/.env",
                     "x/\(extend)y", ".\(extend)env", "name\(prepend)"] {
            await fails("stat", ["path": .string(path)], containing: "invalid characters")
            await fails("create_directory", ["path": .string(path)], containing: "invalid characters")
            await fails("download", ["remote_paths": ["index.html"],
                                     "local_directory": .string(shared.path + "/" + path)], containing: "invalid characters")
        }
        XCTAssertFalse(PathRules.isPlainName("a\(prepend)/b"))
        XCTAssertFalse(PathRules.isPlainName("\(extend)x"))
        XCTAssertTrue(PathRules.isPlainName("Gru\u{308}ße.txt"))
        // Die Pfadlogik selbst trennt wie Server und Dateisystem.
        XCTAssertEqual(RemotePath.normalize("/a/\(extend)b/.."), "/a")
        XCTAssertEqual(RemotePath.normalize("/a\(prepend)/../b"), "/b")
        XCTAssertEqual(RemotePath.parent("/a\(prepend)/b"), "/a\(prepend)")
        XCTAssertNil(RemotePath.relative("/site\u{e9}/x", to: "/sitee\u{301}"), "gleich aussehend, andere Bytes")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).filter { $0.contains(prepend) }, [])
    }

    func testLinkInOtherSpellingIsNotReached() async throws {
        let value = await fails("stat", ["path": "SUB/page.txt"])
        XCTAssertTrue(value.contains("not found"), value)
        await fails("write_file", ["path": "SUB/new.txt", "content": "x"], containing: "create_directory")
        await fails("create_directory", ["path": "SUB/x"], containing: "taken")
    }

    func testPartFilesAreLeftAlone() async throws {
        let part = try local("index.html.dodopart", "paused transfer")
        let result = await ok("download", ["remote_paths": ["index.html"], "local_directory": .string(shared.path)])
        XCTAssertEqual(result["skipped_count"], 1)
        XCTAssertEqual(try String(contentsOf: part, encoding: .utf8), "paused transfer")
        try await put("/site/other.dodopart", "x")
        await fails("download", ["remote_paths": ["other.dodopart"], "local_directory": .string(shared.path)], containing: "partial")
        await fails("write_file", ["path": "other.dodopart", "content": "y"], containing: "partial")
        await fails("rename", ["from": "index.html", "to": "z.dodopart"], containing: "partial")
    }

    func testFileNeverReplacesFolderFromSameCall() async throws {
        try await fs.createDirectories("/site/one/x")
        try await put("/site/one/x/keep.txt", "k")
        try await fs.createDirectories("/site/two")
        try await put("/site/two/x", "file")
        let result = await ok("download", ["remote_paths": ["one/x", "two/x"], "local_directory": .string(shared.path),
                                           "overwrite": true])
        XCTAssertEqual(result["skipped_count"], 1)
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("x/keep.txt"), encoding: .utf8), "k")
    }

    func testProtectedTransfersKeepWhatAppearedMeanwhile() async throws {
        let file = try local("new.txt", "mine")
        try await put("/site/new.txt", "theirs")
        let target = try local("index.html", "local")
        let engine = TransferEngine(store: nil) { [fs] _ in fs! }
        let records = [
            TransferRecord(bookmarkID: bookmark.id, direction: .upload, localPath: file.path, remotePath: "/site/new.txt"),
            TransferRecord(bookmarkID: bookmark.id, direction: .download, localPath: target.path, remotePath: "/site/index.html"),
        ]
        await engine.protectExisting(Set(records.map(\.id)))
        await engine.enqueue(records)
        await engine.waitUntilIdle()
        let states = await engine.snapshot().map(\.record.state)
        XCTAssertEqual(states, [.failed, .failed])
        let remote = try await content("/site/new.txt")
        XCTAssertEqual(remote, "theirs")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "local")
        let left = try await fs.list("/site").filter { $0.name.hasSuffix(".dodopart") }
        XCTAssertTrue(left.isEmpty)
    }

    func testBackslashAndShellCharacters() async throws {
        await fails("stat", ["path": "a\\..\\x"], containing: "backslashes")
        XCTAssertTrue(McpFileSystem.safeForShell("/site/Grüße 1.txt"))
        for path in ["/a & b", "/a'b", "/$(x)", "/(x)", "/a;b", "/a%b", "/a\u{2019};b"] { XCTAssertFalse(McpFileSystem.safeForShell(path), path) }
    }

    func testScalarVariantsFromServerDoNotVanish() {
        XCTAssertEqual(RemotePath.relativeListed("/Bu\u{308}ro/a.txt", to: "/B\u{fc}ro"), "a.txt")
        XCTAssertNil(RemotePath.relativeListed("/anders/a.txt", to: "/B\u{fc}ro"))
    }

    func testPartFileInUploadFolderIsSkipped() async throws {
        try local("pack/a.txt", "a")
        try local("pack/x.DODOPART", "p")
        let result = await ok("upload", ["local_paths": [.string(shared.path + "/pack")]])
        XCTAssertEqual(result["transferred"]?.arrayValue?.count, 1)
    }

    // MARK: Lesen

    func testListSearchAndRead() async throws {
        let page = await ok("list_directory", ["limit": 1])
        XCTAssertEqual(page["total"], 2)
        XCTAssertEqual(page["next_offset"], 1)
        let found = await ok("search", ["pattern": "*.txt"])
        XCTAssertEqual(found["matches"]?.arrayValue?.first?["path"], "sub/page.txt")
        XCTAssertEqual(found["complete"], true)
        let read = await ok("read_file", ["path": "index.html"])
        XCTAssertEqual(read["content"], "hello")
        XCTAssertEqual(read["sha256"], .string(sha256Hex(Data("hello".utf8))))
        await fails("read_file", ["path": "index.html", "max_bytes": 3], containing: "larger than")
        await fails("read_file", ["path": "sub"], containing: "folder")
        await fails("stat", ["path": "missing"], containing: "not found")
    }

    func testVerify() async throws {
        let same = try local("same.html", "hello")
        let other = try local("other.html", "HELLO")
        let a = await ok("verify", ["local_path": .string(same.path), "remote_path": "index.html"])
        XCTAssertEqual(a["identical"], true)
        let b = await ok("verify", ["local_path": .string(other.path), "remote_path": "index.html"])
        XCTAssertEqual(b["identical"], false)
    }

    func testArgumentsAreChecked() async throws {
        await fails("list_directory", ["pfad": "x"], containing: "Unknown argument")
        await fails("list_directory", ["limit": "10"], containing: "wrong type")
        await fails("stat", containing: "missing")
        await fails("rm", containing: "Unknown tool")
    }

    // MARK: Übertragen

    func testDownloadSkipsExistingUnlessOverwrite() async throws {
        try local("index.html", "mine")
        let first = await ok("download", ["remote_paths": ["index.html", "sub"], "local_directory": .string(shared.path)])
        XCTAssertEqual(first["skipped_count"], 1)
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("index.html"), encoding: .utf8), "mine")
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("sub/page.txt"), encoding: .utf8), "page")
        await ok("download", ["remote_paths": ["index.html"], "local_directory": .string(shared.path), "overwrite": true])
        XCTAssertEqual(try String(contentsOf: shared.appendingPathComponent("index.html"), encoding: .utf8), "hello")
    }

    func testUploadSkipsExistingUnlessOverwrite() async throws {
        let file = try local("index.html", "new")
        let first = await ok("upload", ["local_paths": [.string(file.path)]])
        XCTAssertEqual(first["skipped_count"], 1)
        var text = try await content("/site/index.html")
        XCTAssertEqual(text, "hello")
        await ok("upload", ["local_paths": [.string(file.path)], "overwrite": true])
        text = try await content("/site/index.html")
        XCTAssertEqual(text, "new")
        // Andere Schreibweise ersetzt auch mit overwrite nichts.
        let upper = try local("up/Index.html", "other")
        let third = await ok("upload", ["local_paths": [.string(upper.path)], "overwrite": true])
        XCTAssertEqual(third["skipped_count"], 1)
    }

    func testUploadFolderCreatesDirectories() async throws {
        try local("pkg/a/one.txt", "1")
        try local("pkg/.hidden", "h")
        let result = await ok("upload", ["local_paths": [.string(shared.path + "/pkg")], "remote_directory": "deep/er"])
        XCTAssertEqual(result["transferred"]?.arrayValue?.count, 1)
        let text = try await content("/site/deep/er/pkg/a/one.txt")
        XCTAssertEqual(text, "1")
        let hidden = await fs.exists("/site/deep/er/pkg/.hidden")
        XCTAssertFalse(hidden)
    }

    func testLimits() async throws {
        var limits = McpLimits()
        limits.files = 1
        toolbox = makeToolbox(limits)
        try local("many/a", "a")
        try local("many/b", "b")
        await fails("upload", ["local_paths": [.string(shared.path + "/many")]], containing: "at most 1")
        let created = await fs.exists("/site/many")
        XCTAssertFalse(created, "Bei zu vielen Dateien wird gar nichts angelegt")
        limits = McpLimits()
        limits.bytes = 3
        toolbox = makeToolbox(limits)
        await fails("download", ["remote_paths": ["index.html"], "local_directory": .string(shared.path)], containing: "at most")
    }

    func testWriteFileNeedsCurrentHash() async throws {
        await fails("write_file", ["path": "index.html", "content": "x"], containing: "already exists")
        await fails("write_file", ["path": "index.html", "content": "x", "expected_sha256": "00"], containing: "changed")
        await fails("write_file", ["path": "Index.html", "content": "x"], containing: "taken")
        await fails("write_file", ["path": "gone.txt", "content": "x", "expected_sha256": "00"], containing: "no longer exists")
        await fails("write_file", ["path": "nodir/a.txt", "content": "x"], containing: "create_directory")
        let hash = sha256Hex(Data("hello".utf8))
        await ok("write_file", ["path": "index.html", "content": "changed", "expected_sha256": .string(hash)])
        let text = try await content("/site/index.html")
        XCTAssertEqual(text, "changed")
        await ok("write_file", ["path": "sub/new.txt", "content": "n"])
        let names = try await fs.list("/site/sub").map(\.name).sorted()
        XCTAssertEqual(names, ["new.txt", "page.txt"])
    }

    func testRenameNeverReplaces() async throws {
        await fails("rename", ["from": "index.html", "to": "sub/page.txt"], containing: "never replaces")
        await fails("rename", ["from": "sub", "to": "sub/inner"], containing: "inside")
        await fails("rename", ["from": "", "to": "x"], containing: "shared folder")
        await ok("create_directory", ["path": "a/b"])
        await ok("rename", ["from": "index.html", "to": "a/b/start.html"])
        let moved = await fs.exists("/site/a/b/start.html")
        XCTAssertTrue(moved)
    }

    // MARK: Abgleich

    func testCompareAndApply() async throws {
        try local("mirror/new.txt", "new")
        try await fs.createDirectories("/site/mirror")
        try await put("/site/mirror/only-server.txt", "stay")
        let preview = await ok("compare", ["local_directory": .string(shared.path + "/mirror"),
                                           "remote_directory": "mirror", "direction": "upload"])
        XCTAssertEqual(preview["uploads"], 1)
        let id = try XCTUnwrap(preview["plan_id"]?.stringValue)
        let before = await fs.exists("/site/mirror/new.txt")
        XCTAssertFalse(before, "compare ändert nichts")
        let result = await ok("sync_apply", ["plan_id": .string(id)])
        XCTAssertEqual(result["transferred"]?.arrayValue?.count, 1)
        let uploaded = await fs.exists("/site/mirror/new.txt")
        XCTAssertTrue(uploaded)
        let kept = await fs.exists("/site/mirror/only-server.txt")
        XCTAssertTrue(kept, "Gelöscht wird nie")
        await fails("sync_apply", ["plan_id": .string(id)], containing: "does not exist")
    }

    func testApplyRefusesChangedPlanAndReadAccess() async throws {
        try local("mirror/new.txt", "new")
        try await fs.createDirectories("/site/mirror")
        let arguments: [String: JSONValue] = ["local_directory": .string(shared.path + "/mirror"),
                                              "remote_directory": "mirror", "direction": "upload"]
        let first = await ok("compare", arguments)
        try local("mirror/another.txt", "more")
        await fails("sync_apply", ["plan_id": first["plan_id"]!], containing: "changed since")
        let second = await ok("compare", arguments)
        try grant(.read)
        await fails("sync_apply", ["plan_id": second["plan_id"]!], containing: "read-only")
        let uploaded = await fs.exists("/site/mirror/new.txt")
        XCTAssertFalse(uploaded)
    }

    // MARK: Protokoll

    func testLogHasNoContent() async throws {
        await ok("write_file", ["path": "note.txt", "content": "very-private-text"])
        await fails("stat", ["path": "/secret/key"])
        let log = try db.mcpLog()
        XCTAssertEqual(log.map(\.tool), ["stat", "write_file"])
        XCTAssertEqual(log.map(\.success), [false, true])
        XCTAssertFalse(log.contains { $0.detail.contains("very-private-text") })
    }

    func testGrantIsRemovedWithBookmark() throws {
        try db.deleteBookmark(id: bookmark.id)
        XCTAssertNil(try db.mcpGrant(for: bookmark.id))
    }

    func testSavingBookmarkKeepsGrant() throws {
        bookmark.notes = "changed"
        try db.save(bookmark)
        XCTAssertEqual(try db.mcpGrant(for: bookmark.id)?.access, .write)
    }

    // MARK: JSON-RPC

    final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [Data] = []
        func add(_ data: Data) { lock.withLock { lines.append(data) } }
        var messages: [JSONValue] {
            lock.withLock { lines.compactMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
        }
        var raw: [Data] { lock.withLock { lines } }
    }

    func testProtocol() async throws {
        let sink = Sink()
        let server = McpServer(toolbox: toolbox, version: "9.9") { sink.add($0) }
        for line in [
            #"{"jsonrpc":"2.0","id":0,"method":"server/discover"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":"p","method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_file","arguments":{"bookmark":"Web","path":"index.html"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope","arguments":{}}}"#,
            "not json",
        ] {
            await server.receive(Data(line.utf8))
        }
        await server.waitUntilIdle()
        let messages = sink.messages
        func message(_ id: JSONValue) -> JSONValue? { messages.first { $0["id"] == id } }
        XCTAssertEqual(messages.count, 7, "Auf Benachrichtigungen wird nicht geantwortet")
        XCTAssertEqual(message(0)?["error"]?["code"], -32601)
        XCTAssertEqual(message(1)?["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(message(1)?["result"]?["serverInfo"]?["version"], "9.9")
        XCTAssertNotNil(message("p")?["result"])
        let tools = message(2)?["result"]?["tools"]?.arrayValue ?? []
        XCTAssertEqual(tools.count, McpTool.allCases.count)
        XCTAssertFalse(tools.contains { $0["name"]?.stringValue?.contains("delete") == true })
        XCTAssertEqual(message(3)?["result"]?["isError"], false)
        let text = try XCTUnwrap(message(3)?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        XCTAssertTrue(text.contains(#""content":"hello""#), text)
        XCTAssertEqual(message(4)?["error"]?["code"], -32602)
        XCTAssertEqual(message(.null)?["error"]?["code"], -32700)
        XCTAssertFalse(sink.raw.contains { $0.contains(0x0A) }, "Eine Nachricht je Zeile")
    }

    func testCancelledCallIsNotAnswered() async throws {
        let sink = Sink()
        let server = McpServer(toolbox: toolbox, version: "1") { sink.add($0) }
        await server.receive(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_directory","arguments":{"bookmark":"Web"}}}"#.utf8))
        await server.receive(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"write_file","arguments":{"bookmark":"Web","path":"c.txt","content":"c"}}}"#.utf8))
        await server.receive(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#.utf8))
        await server.waitUntilIdle()
        XCTAssertEqual(sink.messages.compactMap { $0["id"] }, [1])
        let written = await fs.exists("/site/c.txt")
        XCTAssertFalse(written)
    }
}
