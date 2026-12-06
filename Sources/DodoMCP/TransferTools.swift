import Foundation
import DodoCore
import DodoConnect
import DodoSync
import DodoTransfer

/// Übertragungen: dieselbe Warteschlange wie in der App (vorläufiger Name, Größen- und Prüfsummen-Kontrolle),
/// ohne gespeicherte Aufträge.
extension McpToolbox {
    func checkVolume(_ records: [TransferRecord]) throws {
        guard records.count <= limits.files else {
            throw McpError(L("\(records.count) Dateien – erlaubt sind höchstens \(limits.files) je Aufruf.",
                             "\(records.count) files – at most \(limits.files) per call are allowed."))
        }
        let total = records.reduce(Int64(0)) { $0 + $1.totalBytes }
        guard total <= limits.bytes else {
            throw McpError(L("\(Format.bytes(total)) – erlaubt sind höchstens \(Format.bytes(limits.bytes)) je Aufruf.",
                             "\(Format.bytes(total)) – at most \(Format.bytes(limits.bytes)) per call are allowed."))
        }
    }

    func checkCount(_ count: Int) throws {
        guard count <= limits.files else {
            throw McpError(L("Zu viele Dateien oder Ordner: höchstens \(limits.files) je Aufruf.",
                             "Too many files or folders: at most \(limits.files) per call."))
        }
    }

    func checkEntries(_ count: Int) throws {
        if count > limits.entries { throw Scanner.tooMany(limits.entries) }
    }

    /// Führt die Aufträge aus. Wird der Aufruf abgebrochen, brechen auch die Übertragungen ab.
    ///
    /// `keeping`: Aufträge, deren Ziel nicht vorhanden sein darf – auch dann nicht, wenn es erst während der
    /// Übertragung entsteht.
    func transfer(_ records: [TransferRecord], keeping: Set<UUID>, context: Context, progress: McpProgress?) async throws
        -> (done: [JSONValue], failed: [JSONValue]) {
        guard !records.isEmpty else { return ([], []) }
        let fs = context.fs
        let engine = TransferEngine(store: nil, defaultLimit: context.bookmark.maxConcurrentTransfers) { _ in fs }
        // Auch wenn das Bookmark nur die Größe vergleicht: Hier schaut niemand zu, also mit Prüfsumme, wo möglich.
        let mode = context.bookmark.verification == .off ? .checksum : context.bookmark.verification
        await engine.setVerification(mode, for: context.bookmark.id)
        await engine.protectExisting(keeping)
        await engine.enqueue(records)
        let stopped = Cancellable()
        let cancelAll: @Sendable () -> Void = { Task { for record in records { await engine.cancel(record.id) } } }
        stopped.set(cancelAll)
        let db = self.db, maximum = limits.bytes, bookmarkID = context.bookmark.id
        // Hochladen und lokales Ersetzen brauchen die Schreibfreigabe.
        let needsWrite = records.contains { $0.direction == .upload || !keeping.contains($0.id) }
        let granted = context.grant
        let reporter = Task {
            for await snapshot in engine.updates {
                let done = snapshot.map(\.record.transferredBytes).reduce(0, +)
                // Abbrechen, wenn mehr ankommt als erlaubt oder die Freigabe inzwischen entzogen wurde.
                let current = try? db.mcpGrant(for: bookmarkID)
                let revoked = current.map { now in
                    now.access == .off || (needsWrite && now.access != .write) || now.remoteRoot != granted.remoteRoot
                        || !Set(granted.localFolders).isSubset(of: now.localFolders) || (granted.allowHidden && !now.allowHidden)
                } ?? true
                if done > maximum || !db.mcpEnabled() || revoked {
                    stopped.cancel()
                }
                await progress?(done, snapshot.map(\.record.totalBytes).reduce(0, +))
            }
        }
        defer { reporter.cancel() }
        await withTaskCancellationHandler {
            await engine.waitUntilIdle()
        } onCancel: {
            cancelAll()
        }
        try Task.checkCancellation()
        if stopped.wasCancelled {
            throw McpError(L("Übertragung abgebrochen: Freigabe entzogen oder Mengengrenze überschritten.",
                             "Transfer stopped: access revoked or volume limit exceeded."))
        }
        var done: [JSONValue] = [], failed: [JSONValue] = []
        for item in await engine.snapshot() {
            let record = item.record
            let entry: [String: JSONValue] = [
                "local_path": .string(record.localPath),
                "remote_path": .string(record.remotePath),
                "bytes": .int(record.totalBytes),
            ]
            if record.state == .completed {
                done.append(.object(entry))
            } else {
                var entry = entry
                entry["error"] = .string(record.errorMessage ?? record.state.displayName)
                failed.append(.object(entry))
            }
        }
        // Ein Fehler der Verbindung soll beim nächsten Aufruf neu verbinden.
        if !failed.isEmpty, done.isEmpty { throw McpError(Self.summary(failed)) }
        return (done, failed)
    }

    private static func summary(_ failed: [JSONValue]) -> String {
        let first = failed.prefix(3).compactMap { entry -> String? in
            guard let path = entry["remote_path"]?.stringValue, let error = entry["error"]?.stringValue else { return nil }
            return "\(path): \(error)"
        }
        return L("Übertragung fehlgeschlagen – ", "Transfer failed – ") + first.joined(separator: "; ")
    }

    private static func skipped(_ path: String, _ reason: String) -> JSONValue {
        ["path": .string(path), "reason": .string(reason)]
    }

    private static var existsReason: String {
        L("schon vorhanden (overwrite nicht gesetzt)", "already exists (overwrite not set)")
    }

    private static func result(_ done: [JSONValue], _ failed: [JSONValue], _ skipped: [JSONValue]) -> JSONValue {
        ["transferred": .array(done), "failed": .array(failed), "skipped": .array(Array(skipped.prefix(200))),
         "skipped_count": .int(Int64(skipped.count))]
    }

    // MARK: Herunterladen

    func download(_ context: Context, _ arguments: Arguments, progress: McpProgress?) async throws -> JSONValue {
        let paths = try arguments.strings("remote_paths")
        let directory = try context.local.check(try arguments.string("local_directory"))
        let overwrite = arguments.flag("overwrite")
        guard !overwrite || context.grant.access == .write else {
            throw McpError(L("Vorhandene lokale Dateien ersetzt die KI nur mit der Freigabe „Lesen und schreiben“.",
                             "Existing local files are only replaced with “Read and write” access."))
        }

        try checkCount(paths.count)
        // Erst vollständig planen und prüfen, dann etwas anlegen.
        var files: [(remote: String, relative: String, size: Int64)] = []
        var folders: [String] = []
        for path in paths {
            let (target, item) = try await existing(context, path)
            guard !target.relative.isEmpty else {
                throw McpError(L("Bitte Dateien oder Unterordner nennen, nicht den ganzen freigegebenen Ordner.",
                                 "Please name files or subfolders, not the whole shared folder."))
            }
            let name = RemotePath.lastComponent(target.path)
            if item.isDirectory {
                folders.append(name)
                for child in try await Scanner.remote(context.remote, root: target.path, limit: limits.entries) {
                    if child.isDirectory {
                        folders.append(name + "/" + child.relative)
                    } else {
                        files.append((child.item.path, name + "/" + child.relative, child.item.size))
                    }
                }
            } else {
                files.append((target.path, name, item.size))
            }
            try checkEntries(files.count + folders.count)
        }
        try checkCount(folders.count)

        var records: [TransferRecord] = []
        var skipped: [JSONValue] = []
        var targets = Set(try folders.map { try context.local.check(directory.path + "/" + $0).path.lowercased() })
        for file in files {
            let url: URL
            do {
                url = try context.local.checkDownloadTarget(directory.path + "/" + file.relative)
            } catch let error as McpError {
                skipped.append(Self.skipped(file.remote, error.message))
                continue
            }
            // Zwei Namen, die sich nur in der Schreibweise unterscheiden, sind auf dem Mac dieselbe Datei.
            guard targets.insert(url.path.lowercased()).inserted else {
                skipped.append(Self.skipped(file.remote, L("zwei Quellen mit demselben Ziel", "two sources with the same target")))
                continue
            }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    skipped.append(Self.skipped(url.path, L("am Ziel liegt ein Ordner", "a folder is in the way")))
                    continue
                }
                if !overwrite {
                    skipped.append(Self.skipped(url.path, Self.existsReason))
                    continue
                }
            }
            records.append(TransferRecord(bookmarkID: context.bookmark.id, direction: .download, localPath: url.path,
                                          remotePath: file.remote, totalBytes: file.size))
        }
        try checkVolume(records)
        for folder in folders {
            let url = try context.local.check(directory.path + "/" + folder)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let (done, failed) = try await transfer(records, keeping: overwrite ? [] : Set(records.map(\.id)),
                                                context: context, progress: progress)
        return Self.result(done, failed, skipped)
    }

    // MARK: Hochladen

    /// Legt fehlende Ordner auf dem Server an – nur innerhalb des freigegebenen Ordners.
    @discardableResult
    func makeDirectories(_ context: Context, _ target: RemoteTarget) async throws -> Int {
        var path = context.remote.root
        var created = 0
        for name in target.components {
            path = RemotePath.join(path, name)
            let step = try context.remote.target(path)
            if let item = try await context.remote.occupant(of: step) {
                guard item.isDirectory, item.name == name else {
                    throw McpError(L("„\(path)“ ist durch „\(item.name)“ belegt.", "“\(path)” is taken by “\(item.name)”."))
                }
            } else {
                try await context.fs.createDirectory(path)
                context.remote.forgetListings()
                created += 1
            }
        }
        return created
    }

    func upload(_ context: Context, _ arguments: Arguments, progress: McpProgress?) async throws -> JSONValue {
        let paths = try arguments.strings("local_paths")
        let directory = try context.remote.target(arguments.optionalString("remote_directory") ?? "")
        let overwrite = arguments.flag("overwrite")

        try checkCount(paths.count)
        var files: [(url: URL, relative: String, size: Int64)] = []
        var folders: [String] = []
        for path in paths {
            try checkEntries(files.count + folders.count)
            let url = try context.local.check(path)
            var info = Darwin.stat()
            guard lstat(url.path, &info) == 0 else { throw McpError(DodoError.notFound(path).userMessage) }
            let name = url.lastPathComponent
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                folders.append(name)
                for child in try Scanner.local(url, allowHidden: context.grant.allowHidden, limit: limits.entries) {
                    if child.isDirectory {
                        folders.append(name + "/" + child.relative)
                    } else {
                        files.append((URL(fileURLWithPath: child.item.path), name + "/" + child.relative, child.item.size))
                    }
                }
            case S_IFREG:
                files.append((url, name, Int64(info.st_size)))
            default:
                throw McpError(L("„\(path)“ ist keine Datei und kein Ordner.", "“\(path)” is neither a file nor a folder."))
            }
        }

        var records: [TransferRecord] = []
        var skipped: [JSONValue] = []
        var targets = Set<String>()
        for file in files {
            let target: RemoteTarget
            do {
                target = try context.remote.target(RemotePath.join(directory.path, file.relative))
            } catch let error as McpError {
                skipped.append(Self.skipped(file.url.path, error.message))
                continue
            }
            guard targets.insert(target.path.lowercased()).inserted else {
                skipped.append(Self.skipped(file.url.path, L("zwei Quellen mit demselben Ziel", "two sources with the same target")))
                continue
            }
            do {
                if let item = try await context.remote.occupant(of: target) {
                    if item.isDirectory {
                        skipped.append(Self.skipped(target.path, L("am Ziel liegt ein Ordner", "a folder is in the way")))
                        continue
                    }
                    if !overwrite || item.name != RemotePath.lastComponent(target.path) {
                        skipped.append(Self.skipped(target.path, Self.existsReason))
                        continue
                    }
                }
            } catch let error as McpError {
                skipped.append(Self.skipped(target.path, error.message))
                continue
            }
            records.append(TransferRecord(bookmarkID: context.bookmark.id, direction: .upload, localPath: file.url.path,
                                          remotePath: target.path, totalBytes: file.size))
        }
        try checkCount(folders.count)
        try checkVolume(records)
        try await makeDirectories(context, directory)
        for folder in folders {
            try await makeDirectories(context, try context.remote.target(RemotePath.join(directory.path, folder)))
        }
        let (done, failed) = try await transfer(records, keeping: overwrite ? [] : Set(records.map(\.id)),
                                                context: context, progress: progress)
        return Self.result(done, failed, skipped)
    }

    // MARK: Textdatei schreiben

    func writeFile(_ context: Context, _ arguments: Arguments) async throws -> JSONValue {
        let content = Data(try arguments.string("content").utf8)
        guard Int64(content.count) <= limits.textBytes else {
            throw McpError(L("Der Inhalt ist größer als \(Format.bytes(limits.textBytes)).",
                             "The content is larger than \(Format.bytes(limits.textBytes))."))
        }
        let target = try context.remote.target(try arguments.string("path"))
        guard !target.relative.isEmpty else { throw McpError(L("Der Dateiname fehlt.", "The file name is missing.")) }
        let expected = arguments.optionalString("expected_sha256")?.lowercased()
        let name = RemotePath.lastComponent(target.path)

        if let item = try await context.remote.occupant(of: target) {
            guard item.name == name, !item.isDirectory else {
                throw McpError(L("„\(target.path)“ ist durch „\(item.name)“ belegt.", "“\(target.path)” is taken by “\(item.name)”."))
            }
            guard let expected else {
                throw McpError(L("„\(target.path)“ gibt es schon. Erst mit read_file lesen und dessen sha256 als expected_sha256 mitgeben.",
                                 "“\(target.path)” already exists. Read it with read_file first and pass its sha256 as expected_sha256."))
            }
            let current = try await fetchSmall(context, target, item, maximum: limits.textBytes)
            guard sha256Hex(current) == expected else {
                throw McpError(L("„\(target.path)“ wurde seit dem Lesen geändert. Nichts geschrieben.",
                                 "“\(target.path)” has changed since it was read. Nothing was written."))
            }
        } else {
            guard expected == nil else {
                throw McpError(L("„\(target.path)“ gibt es nicht mehr. Nichts geschrieben.",
                                 "“\(target.path)” no longer exists. Nothing was written."))
            }
            guard try await context.remote.inspect(context.remote.target(RemotePath.parent(target.path)))?.isDirectory == true else {
                throw McpError(L("Der Ordner für „\(target.path)“ fehlt. Erst mit create_directory anlegen.",
                                 "The folder for “\(target.path)” is missing. Create it with create_directory first."))
            }
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("content")
        try content.write(to: source)
        let record = TransferRecord(bookmarkID: context.bookmark.id, direction: .upload, localPath: source.path,
                                    remotePath: target.path, totalBytes: Int64(content.count))
        let (_, failed) = try await transfer([record], keeping: expected == nil ? [record.id] : [],
                                             context: context, progress: nil)
        guard failed.isEmpty else { throw McpError(Self.summary(failed)) }
        return ["path": .string(target.relative), "size": .int(Int64(content.count)), "sha256": .string(sha256Hex(content))]
    }

    // MARK: Ordner und Namen

    func createDirectory(_ context: Context, _ arguments: Arguments) async throws -> JSONValue {
        let target = try context.remote.target(try arguments.string("path"))
        let created = try await makeDirectories(context, target)
        return ["path": .string(target.relative), "created": .bool(created > 0)]
    }

    func rename(_ context: Context, _ arguments: Arguments) async throws -> JSONValue {
        let (source, item) = try await existing(context, try arguments.string("from"))
        let destination = try context.remote.target(try arguments.string("to"))
        guard !source.relative.isEmpty, !destination.relative.isEmpty else {
            throw McpError(L("Der freigegebene Ordner selbst lässt sich nicht umbenennen.",
                             "The shared folder itself cannot be renamed."))
        }
        guard source.path != destination.path,
              !(item.isDirectory && RemotePath.relative(destination.path, to: source.path) != nil) else {
            throw McpError(L("Das Ziel liegt in der Quelle oder ist dieselbe.", "The target is the source or lies inside it."))
        }
        if let occupant = try await context.remote.occupant(of: destination) {
            // Nur die Schreibweise desselben Eintrags zu ändern ist erlaubt.
            let sameEntry = RemotePath.parent(source.path) == RemotePath.parent(destination.path)
                && occupant.name == RemotePath.lastComponent(source.path)
            guard sameEntry else {
                throw McpError(L("„\(destination.path)“ gibt es schon. Umbenennen ersetzt nie etwas.",
                                 "“\(destination.path)” already exists. Renaming never replaces anything."))
            }
        }
        guard try await context.remote.inspect(context.remote.target(RemotePath.parent(destination.path)))?.isDirectory == true else {
            throw McpError(L("Der Zielordner fehlt.", "The target folder is missing."))
        }
        try await context.fs.rename(from: source.path, to: destination.path)
        return ["from": .string(source.relative), "to": .string(destination.relative)]
    }

    // MARK: Abgleich ausführen

    func syncApply(_ arguments: Arguments, progress: McpProgress?) async throws -> JSONValue {
        let id = try arguments.string("plan_id")
        guard let plan = plans[id], Date().timeIntervalSince(plan.created) < limits.planLifetime else {
            throw McpError(L("Diese Vorschau gibt es nicht (mehr). Bitte compare erneut aufrufen.",
                             "This preview does not exist (any more). Please call compare again."))
        }
        guard let bookmark = try db.bookmarks().first(where: { $0.id == plan.bookmarkID }) else {
            throw McpError(L("Das Bookmark gibt es nicht mehr.", "The bookmark no longer exists."))
        }
        let (allowed, grant) = try permitted(bookmark.id.uuidString, write: true)
        return try await withContext(allowed, grant) { context in
            let local = try self.localDirectory(context, plan.localDirectory)
            let remote = try context.remote.target(plan.remoteDirectory)
            let actions = try await self.syncActions(context, local: local, remote: remote, mode: plan.mode)
            guard actions == plan.actions else {
                throw McpError(L("Seit der Vorschau hat sich etwas geändert. Nichts ausgeführt – bitte compare erneut aufrufen.",
                                 "Something changed since the preview. Nothing was done – please call compare again."))
            }
            return try await self.apply(plan, context: context, local: local, remote: remote, id: id, progress: progress)
        }
    }

    private func apply(_ plan: SyncPlan, context: Context, local: URL, remote: RemoteTarget, id: String,
                       progress: McpProgress?) async throws -> JSONValue {
        var records: [TransferRecord] = []
        var localFolders: [URL] = []
        var remoteFolders: [RemoteTarget] = []
        var skipped: [JSONValue] = []
        // Wo die Vorschau am Ziel nichts sah, darf auch beim Ausführen nichts ersetzt werden.
        var keeping = Set<UUID>()
        for action in plan.actions {
            guard action.operation == .upload || action.operation == .download else {
                skipped.append(Self.skipped(action.relativePath, L("Konflikt – in der App lösen", "conflict – resolve in the app")))
                continue
            }
            let localURL: URL
            let target: RemoteTarget
            do {
                localURL = try context.local.check(local.path + "/" + action.relativePath)
                target = try context.remote.target(RemotePath.join(remote.path, action.relativePath))
            } catch let error as McpError {
                skipped.append(Self.skipped(action.relativePath, error.message))
                continue
            }
            // Verknüpfungen und Namen, die sich nur in der Schreibweise unterscheiden, nicht überschreiben.
            do {
                if action.operation == .upload {
                    if let item = try await context.remote.occupant(of: target),
                       item.name != RemotePath.lastComponent(target.path) {
                        skipped.append(Self.skipped(target.path, Self.existsReason))
                        continue
                    }
                } else {
                    _ = try await context.remote.inspect(target)
                    if action.remote?.isDirectory != true { _ = try context.local.checkDownloadTarget(localURL.path) }
                }
            } catch let error as McpError {
                skipped.append(Self.skipped(action.relativePath, error.message))
                continue
            }
            if action.operation == .upload {
                if action.local?.isDirectory == true {
                    remoteFolders.append(target)
                } else {
                    records.append(TransferRecord(bookmarkID: context.bookmark.id, direction: .upload,
                                                  localPath: localURL.path, remotePath: target.path,
                                                  totalBytes: action.local?.size ?? 0))
                }
            } else if action.remote?.isDirectory == true {
                localFolders.append(localURL)
            } else if action.local == nil, FileManager.default.fileExists(atPath: localURL.path) {
                // Die Vorschau kannte hier nichts – es ist etwas, das der Vergleich auslässt.
                skipped.append(Self.skipped(localURL.path, Self.existsReason))
            } else {
                records.append(TransferRecord(bookmarkID: context.bookmark.id, direction: .download,
                                              localPath: localURL.path, remotePath: target.path,
                                              totalBytes: action.remote?.size ?? 0))
            }
        }
        for record in records {
            if let action = plan.actions.first(where: {
                RemotePath.join(remote.path, $0.relativePath) == record.remotePath
            }), action.reason == .onlyLocal || action.reason == .onlyRemote {
                keeping.insert(record.id)
            }
        }
        try checkCount(remoteFolders.count + localFolders.count)
        try checkVolume(records)
        // Eine Vorschau gilt genau einmal.
        plans[id] = nil
        for folder in localFolders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for folder in remoteFolders { try await makeDirectories(context, folder) }
        for record in records where record.direction == .upload {
            try await makeDirectories(context, try context.remote.target(RemotePath.parent(record.remotePath)))
        }
        let (done, failed) = try await transfer(records, keeping: keeping, context: context, progress: progress)
        return Self.result(done, failed, skipped)
    }
}
