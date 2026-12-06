import Foundation
import DodoCore
import DodoConnect
import DodoTransfer
import DodoSync
import DodoMCP

// `dodo` – Kommandozeile zu ftp-dodo für Skripte und Automatisierung.
// Nutzt dieselben Bookmarks (Datenbank) und Passwörter (Schlüsselbund) wie die App.

let usage = """
dodo – Kommandozeile zu ftp-dodo

  dodo bookmarks                                   Bookmarks auflisten
  dodo add --name N --host H [--user U] [--port P] [--protocol sftp|ftp|ftps|webdav|nextcloud|s3|b2]
           [--key DATEI | --system-ssh] [--region R] [--plain-http] [--insecure-tls]
  dodo ls   <bookmark>[:pfad]                      Ordner auflisten
  dodo get  <bookmark>:<datei-oder-ordner> [ziel]  herunterladen (setzt Abgebrochenes fort)
  dodo put  <datei-oder-ordner>… <bookmark>:<ordner>  hochladen
  dodo rm   <bookmark>:<pfad>                      löschen (Ordner samt Inhalt)
  dodo sync <bookmark> <lokaler-ordner> <server-ordner> [--mode upload|download|both] [--delete] [--yes]
                                                   ohne --yes nur Vorschau, es wird nichts geändert

  dodo mcp                                         MCP-Schnittstelle für KI-Programme (Freigabe in der App)

           Versteckte Dateien in Ordnern kommen mit, außer das Bookmark sagt „Auslassen“; --skip-hidden bzw.
           --include-hidden geht vor. .DS_Store aus Ordnern wird nie übertragen.

           get und put ersetzen vorhandene Dateien; mit --skip-existing bleiben sie unberührt,
           mit --newer-only wird nur ersetzt, wenn die Quelle neuer ist.

Optionen:  --accept-new-host-key   unbekannten SSH-Servern ohne Rückfrage vertrauen (geänderte Schlüssel werden
                                  weiterhin abgelehnt) – für Skripte, die ohne Terminal laufen
Umgebung:  DODO_DB=<pfad>         verwendet eine andere Datenbank als die der App (gilt auch für die App selbst).
"""

struct CLIError: Error { let message: String }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("dodo: " + message + "\n").utf8))
    exit(1)
}

let interactive = isatty(STDIN_FILENO) != 0
nonisolated(unsafe) var acceptNewHostKeys = false

func ask(_ question: String) -> Bool {
    guard interactive else { return false }
    print(question + " [j/N] ", terminator: "")
    let answer = readLine()?.lowercased() ?? ""
    return answer == "j" || answer == "ja" || answer == "y" || answer == "yes"
}

func askSecret(_ prompt: String) -> String? {
    guard interactive, let pointer = getpass(prompt + " ") else { return nil }
    return String(cString: pointer)
}

/// Schlüsselbund plus in dieser Sitzung eingegebene Passwörter.
final class CLISecrets: SecretStore, @unchecked Sendable {
    let base = KeychainStore()
    var session: [String: String] = [:]
    func secret(for account: String) throws -> String? { try session[account] ?? base.secret(for: account) }
    func setSecret(_ secret: String?, for account: String) throws { session[account] = secret }
}

func openDatabase() throws -> DodoDatabase {
    let path = ProcessInfo.processInfo.environment["DODO_DB"]
    return try DodoDatabase(url: path.map { URL(fileURLWithPath: $0) } ?? DodoDatabase.defaultURL)
}

func findBookmark(_ name: String, in db: DodoDatabase) throws -> Bookmark {
    let all = try db.bookmarks()
    if let exact = all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString == name }) { return exact }
    throw CLIError(message: L("Kein Bookmark namens „\(name)“. Vorhanden: \(all.map(\.name).joined(separator: ", "))",
                              "No bookmark named “\(name)”. Available: \(all.map(\.name).joined(separator: ", "))"))
}

func connect(_ bookmark: Bookmark, db: DodoDatabase) async throws -> RemoteFileSystem {
    let secrets = CLISecrets()
    let needsPassword = bookmark.kind == .sftp ? bookmark.authMethod == .password : bookmark.kind.isObjectStorage || !bookmark.username.isEmpty
    if needsPassword, (try? secrets.secret(for: bookmark.keychainAccount)) ?? nil == nil {
        guard let password = askSecret(L("Passwort für \(bookmark.subtitle):", "Password for \(bookmark.subtitle):")) else {
            throw CLIError(message: L("Kein Passwort im Schlüsselbund und keine Eingabe möglich.", "No password in the keychain and no way to ask."))
        }
        try secrets.setSecret(password, for: bookmark.keychainAccount)
    }
    let policy = HostKeyPolicy(store: db) { challenge in
        if case .changed(let previous) = challenge.verdict {
            print(L("WARNUNG: Der Schlüssel von \(challenge.host) hat sich geändert!\n  bisher: \(previous)\n  jetzt:  \(challenge.fingerprint)",
                    "WARNING: the key of \(challenge.host) has changed!\n  before: \(previous)\n  now:    \(challenge.fingerprint)"))
        } else {
            print(L("Unbekannter Server \(challenge.host):\(challenge.port)\n  \(challenge.keyType) \(challenge.fingerprint)",
                    "Unknown server \(challenge.host):\(challenge.port)\n  \(challenge.keyType) \(challenge.fingerprint)"))
        }
        if challenge.verdict == .unknown, acceptNewHostKeys { return true }
        return ask(L("Diesem Schlüssel vertrauen?", "Trust this key?"))
    }
    return try await ConnectionFactory.connect(bookmark: bookmark, secrets: secrets, hostKeyPolicy: policy) { request in
        switch request.kind {
        case .info: print(request.text); return ""
        case .confirm: return ask(request.text) ? "yes" : nil
        case .secret: return askSecret(request.text)
        }
    }
}

/// Zerlegt "bookmark:pfad".
func split(_ argument: String) throws -> (String, String) {
    guard let colon = argument.firstIndex(of: ":") else { return (argument, "") }
    return (String(argument[..<colon]), String(argument[argument.index(after: colon)...]))
}

func resolve(_ path: String, fs: RemoteFileSystem, bookmark: Bookmark) async throws -> String {
    if path.hasPrefix("/") { return RemotePath.normalize(path) }
    let base = bookmark.remoteStartPath.isEmpty ? try await fs.homeDirectory() : bookmark.remoteStartPath
    return path.isEmpty ? base : RemotePath.join(base, path)
}

/// Lässt die Warteschlange laufen und zeigt den Fortschritt; `false`, wenn etwas fehlschlug.
func runQueue(_ records: [TransferRecord], fs: RemoteFileSystem, bookmark: Bookmark) async -> Bool {
    let engine = TransferEngine(store: nil, defaultLimit: bookmark.maxConcurrentTransfers) { _ in fs }
    await engine.setVerification(bookmark.verification, for: bookmark.id)
    await engine.enqueue(records)
    let printer = Task {
        for await snapshot in engine.updates {
            let done = snapshot.filter { $0.record.state == .completed }.count
            let bytes = snapshot.map(\.record.transferredBytes).reduce(0, +)
            let speed = snapshot.map(\.bytesPerSecond).reduce(0, +)
            if interactive { print("\r\(done)/\(snapshot.count)  \(Format.bytes(bytes))  \(Format.speed(speed))        ", terminator: "") }
            fflush(stdout)
        }
    }
    await engine.waitUntilIdle()
    printer.cancel()
    if interactive { print() }
    var ok = true
    for item in await engine.snapshot() where item.record.state != .completed {
        ok = false
        FileHandle.standardError.write(Data("  ✗ \(item.record.fileName): \(item.record.errorMessage ?? item.record.state.displayName)\n".utf8))
    }
    return ok
}

/// Lässt nach `policy` Aufträge weg, deren Ziel schon vorhanden ist, und meldet, wie viele.
func applyExistingPolicy(_ records: [TransferRecord], fs: RemoteFileSystem, policy: ExistingFilePolicy) async -> [TransferRecord] {
    guard policy != .replace else { return records }
    var choices: [UUID: ConflictChoice] = [:]
    for conflict in await TransferConflicts.find(records, fs: fs) {
        choices[conflict.id] = TransferConflicts.choice(for: conflict, policy: policy) ?? .skip
    }
    let skipped = choices.values.filter { $0 == .skip }.count
    if skipped > 0 { print(L("\(skipped) vorhandene Datei(en) übersprungen.", "\(skipped) existing file(s) skipped.")) }
    return await TransferConflicts.apply(choices, to: records, fs: fs)
}

func run(_ arguments: [String]) async throws {
    var args = arguments
    guard !args.isEmpty else { print(usage); return }
    if let index = args.firstIndex(of: "--accept-new-host-key") {
        args.remove(at: index)
        acceptNewHostKeys = true
    }
    guard !args.isEmpty else { print(usage); return }
    let command = args.removeFirst()
    func flag(_ name: String) -> Bool {
        guard let index = args.firstIndex(of: name) else { return false }
        args.remove(at: index)
        return true
    }
    func option(_ name: String) -> String? {
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        let value = args[index + 1]
        args.removeSubrange(index...index + 1)
        return value
    }

    // Die Kommandozeile fragt nie nach: ohne Angabe wird ersetzt (wie bisher).
    let skipExisting = flag("--skip-existing"), newerOnly = flag("--newer-only")
    if skipExisting && newerOnly { throw CLIError(message: "--skip-existing und --newer-only schließen sich aus") }
    let skipHidden = flag("--skip-hidden"), includeHidden = flag("--include-hidden")
    if skipHidden && includeHidden { throw CLIError(message: "--skip-hidden und --include-hidden schließen sich aus") }
    /// Die Kommandozeile fragt nie nach: ohne „Auslassen“ im Bookmark kommt Verstecktes mit.
    func chosen(_ selection: HiddenSelection, _ bookmark: Bookmark) -> (records: [TransferRecord], directories: [String]) {
        let include = includeHidden || (!skipHidden && bookmark.hiddenFilePolicy != .skip)
        if !include, let finding = selection.finding {
            print(L("\(finding.files) versteckte Datei(en) ausgelassen.", "\(finding.files) hidden file(s) left out."))
        }
        return selection.result(includeHidden: include)
    }
    let existingPolicy: ExistingFilePolicy = skipExisting ? .skip : (newerOnly ? .newer : .replace)

    switch command {
    case "help", "-h", "--help":
        print(usage)

    case "mcp":
        // Im App-Paket liegt der Helfer unter Contents/Helpers; von dort die Version der App übernehmen.
        let executable = Bundle.main.executableURL?.resolvingSymlinksInPath()
        let info = executable?.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let plist = info.flatMap { NSDictionary(contentsOf: $0) }
        let version = plist?["CFBundleShortVersionString"] as? String ?? "dev"
        await McpStdio.run(db: try openDatabase(), version: version)

    case "bookmarks":
        for bookmark in try openDatabase().bookmarks() {
            print("\(bookmark.name)\t\(bookmark.kind.rawValue)\t\(bookmark.subtitle)")
        }

    case "add":
        guard let name = option("--name"), let host = option("--host") else { throw CLIError(message: "add: --name und --host fehlen") }
        let kind = try option("--protocol").map { value -> ProtocolKind in
            guard let kind = ProtocolKind(rawValue: value), kind.isImplemented else { throw CLIError(message: "Unbekanntes Protokoll „\(value)“") }
            return kind
        } ?? .sftp
        var bookmark = Bookmark(name: name, kind: kind, host: host, port: Int(option("--port") ?? "") ?? kind.defaultPort,
                                username: option("--user") ?? "", region: option("--region") ?? "")
        if let key = option("--key") { bookmark.authMethod = .privateKey; bookmark.privateKeyPath = key }
        if flag("--system-ssh") { bookmark.authMethod = .systemSSH }
        bookmark.plainHTTP = flag("--plain-http")
        bookmark.allowInvalidCertificate = flag("--insecure-tls")
        if bookmark.plainHTTP, bookmark.port == 443 { bookmark.port = 80 }
        let db = try openDatabase()
        if let existing = try db.bookmarks().first(where: { $0.name == name }) { try db.deleteBookmark(id: existing.id) }
        try db.save(bookmark)
        print(L("Bookmark „\(name)“ gespeichert. Ein Passwort trägst du in der App ein (Schlüsselbund).",
                "Bookmark “\(name)” saved. Enter a password in the app (keychain)."))

    case "ls":
        guard let target = args.first else { throw CLIError(message: "ls: Bookmark fehlt") }
        let (name, path) = try split(target)
        let db = try openDatabase()
        let bookmark = try findBookmark(name, in: db)
        let fs = try await connect(bookmark, db: db)
        let items = try await fs.list(try await resolve(path, fs: fs, bookmark: bookmark))
        let formatter = ISO8601DateFormatter()
        for item in items.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let mode = (item.isDirectory ? "d" : "-") + (item.permissions.map { Permissions.symbolic($0) } ?? "---------")
            let date = item.modified.map { formatter.string(from: $0) } ?? "-"
            print("\(mode)  \(String(item.size).leftPad(12))  \(date)  \(item.name)\(item.isDirectory ? "/" : "")")
        }
        await fs.disconnect()

    case "get":
        guard let source = args.first else { throw CLIError(message: "get: Quelle fehlt") }
        let (name, path) = try split(source)
        let db = try openDatabase()
        let bookmark = try findBookmark(name, in: db)
        let fs = try await connect(bookmark, db: db)
        let item = try await fs.stat(try await resolve(path, fs: fs, bookmark: bookmark))
        let destination = URL(fileURLWithPath: args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let complete = try await TransferPlanner.downloadPlan(items: [item], fs: fs, localDirectory: destination, bookmarkID: bookmark.id)
        let plan = chosen(.downloads(complete, items: [item], localDirectory: destination), bookmark)
        try TransferPlanner.createLocalDirectories(plan.directories)
        let planned = plan.records
        let records = await applyExistingPolicy(planned, fs: fs, policy: existingPolicy)
        let ok = await runQueue(records, fs: fs, bookmark: bookmark)
        await fs.disconnect()
        if !ok { exit(2) }

    case "put":
        guard args.count >= 2, let target = args.last else { throw CLIError(message: "put: Quelle und Ziel fehlen") }
        let (name, path) = try split(target)
        let db = try openDatabase()
        let bookmark = try findBookmark(name, in: db)
        let fs = try await connect(bookmark, db: db)
        let directory = try await resolve(path, fs: fs, bookmark: bookmark)
        let sources = args.dropLast().map { URL(fileURLWithPath: $0) }
        for source in sources where !FileManager.default.fileExists(atPath: source.path) {
            throw CLIError(message: L("„\(source.path)“ gibt es nicht.", "“\(source.path)” does not exist."))
        }
        let complete = TransferPlanner.uploads(localURLs: sources, remoteDirectory: directory, bookmarkID: bookmark.id)
        let plan = chosen(.uploads(complete, localURLs: sources, remoteDirectory: directory), bookmark)
        for folder in plan.directories { try await fs.createDirectories(folder) }
        let records = await applyExistingPolicy(plan.records, fs: fs, policy: existingPolicy)
        let ok = await runQueue(records, fs: fs, bookmark: bookmark)
        await fs.disconnect()
        if !ok { exit(2) }

    case "rm":
        guard let target = args.first else { throw CLIError(message: "rm: Ziel fehlt") }
        let (name, path) = try split(target)
        guard !path.isEmpty else { throw CLIError(message: "rm: Pfad fehlt") }
        let db = try openDatabase()
        let bookmark = try findBookmark(name, in: db)
        let fs = try await connect(bookmark, db: db)
        try await fs.removeRecursively(try await fs.stat(try await resolve(path, fs: fs, bookmark: bookmark)))
        await fs.disconnect()

    case "sync":
        let modeName = option("--mode") ?? "upload"
        guard let mode = ["upload": SyncMode.upload, "download": .download, "both": .twoWay][modeName] else {
            throw CLIError(message: "sync: --mode upload|download|both")
        }
        let delete = flag("--delete"), yes = flag("--yes")
        guard args.count == 3 else { throw CLIError(message: "sync: <bookmark> <lokaler-ordner> <server-ordner>") }
        let db = try openDatabase()
        let bookmark = try findBookmark(args[0], in: db)
        let local = URL(fileURLWithPath: args[1])
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: local.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CLIError(message: L("„\(local.path)“ ist kein Ordner.", "“\(local.path)” is not a folder."))
        }
        let fs = try await connect(bookmark, db: db)
        let remote = try await resolve(args[2], fs: fs, bookmark: bookmark)
        let actions = try await SyncRunner.preview(fs: fs, localRoot: local, remoteRoot: remote,
                                                   options: SyncOptions(mode: mode, deleteOrphans: delete))
        if actions.isEmpty { print(L("Alles ist synchron.", "Everything is in sync.")) }
        for action in actions {
            let note = action.operation == .conflict ? L("  (wird übersprungen – in der App lösen)", "  (skipped – resolve in the app)") : ""
            print("\(action.operation.rawValue.rightPad(13)) \(action.relativePath)  – \(action.reason.displayName)\(note)")
        }
        if !actions.isEmpty, !yes {
            print(L("\nNur Vorschau. Mit --yes ausführen.", "\nPreview only. Run with --yes to apply."))
        } else if !actions.isEmpty {
            let engine = TransferEngine(store: nil, defaultLimit: bookmark.maxConcurrentTransfers) { _ in fs }
            await engine.setVerification(bookmark.verification, for: bookmark.id)
            let summary = try await SyncRunner.execute(actions, fs: fs, localRoot: local, remoteRoot: remote, bookmarkID: bookmark.id, engine: engine)
            await engine.waitUntilIdle()
            let failed = await engine.snapshot().filter { $0.record.state != .completed }
            print(L("\(summary.transfers) übertragen, \(summary.deletions) gelöscht, \(summary.skipped) übersprungen, \(failed.count) fehlgeschlagen.",
                    "\(summary.transfers) transferred, \(summary.deletions) deleted, \(summary.skipped) skipped, \(failed.count) failed."))
            for item in failed { FileHandle.standardError.write(Data("  ✗ \(item.record.fileName): \(item.record.errorMessage ?? "")\n".utf8)) }
            if !failed.isEmpty { await fs.disconnect(); exit(2) }
        }
        await fs.disconnect()

    default:
        throw CLIError(message: L("Unbekannter Befehl „\(command)“.\n\n\(usage)", "Unknown command “\(command)”.\n\n\(usage)"))
    }
}

extension String {
    func leftPad(_ width: Int) -> String { count >= width ? self : String(repeating: " ", count: width - count) + self }
    func rightPad(_ width: Int) -> String { count >= width ? self : self + String(repeating: " ", count: width - count) }
}

do {
    try await run(Array(CommandLine.arguments.dropFirst()))
} catch let error as CLIError {
    fail(error.message)
} catch {
    fail(error.userMessage)
}
