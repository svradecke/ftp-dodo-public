import Foundation
import DodoCore

/// FTP und FTPS über das `curl` des Systems.
///
/// Entscheidung: FTP hat viele Fallstricke (aktiv/passiv, EPSV, TLS-Sitzungswiederverwendung auf dem Datenkanal,
/// Listenformate). libcurl löst sie seit Jahrzehnten zuverlässig und liegt jedem macOS bei – daher keine eigene
/// FTP-Implementierung. Jede Aktion ist ein kurzer curl-Aufruf; Zugangsdaten gehen über die Standardeingabe
/// (Konfiguration `-K -`), nie über die Kommandozeile, wo andere Prozesse sie lesen könnten. Auch die FTP-Befehle
/// mit Dateinamen stehen in der Konfiguration: Als Programmargument zerlegt macOS die Umlaute (aus „ü“ wird „u“ mit
/// Trema), und der Server bekäme einen anderen Namen.
public final class FTPFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let username: String
    private let password: String
    private let useTLS: Bool
    private let allowInvalidCertificate: Bool
    private let lock = NSLock()
    private var supportsMLSD = true

    public var isEncrypted: Bool { useTLS }
    public var preservesModificationDates: Bool { false }

    public init(host: String, port: Int, username: String, password: String, useTLS: Bool, allowInvalidCertificate: Bool = false) {
        self.host = host; self.port = port
        self.username = username.isEmpty ? "anonymous" : username
        self.password = password
        self.useTLS = useTLS
        self.allowInvalidCertificate = allowInvalidCertificate
    }

    /// Prüft Erreichbarkeit und Anmeldung.
    public func connect() async throws { _ = try await list("/") }

    public func disconnect() async {}

    // MARK: curl

    private func url(_ path: String, directory: Bool = false) -> String {
        // Port 990 ist „implizites“ FTPS; sonst wird TLS ausdrücklich per AUTH TLS ausgehandelt.
        let scheme = useTLS && port == 990 ? "ftps" : "ftp"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ";?#%")
        let encoded = RemotePath.normalize(path).split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }.joined(separator: "/")
        // Doppelter Schrägstrich = absoluter Pfad auf dem Server, nicht relativ zum Anmeldeordner.
        var result = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host):\(port)//\(encoded)"
        if directory && !result.hasSuffix("/") { result += "/" }
        return result
    }

    private func config(commands: [String] = []) -> Data {
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var lines = ["user = \(quoted(username + ":" + password))", "silent", "show-error", "connect-timeout = 15",
                     "ftp-create-dirs"]
        if useTLS {
            lines.append("ssl-reqd") // TLS erzwingen: lieber keine Verbindung als eine unverschlüsselte
            if allowInvalidCertificate { lines.append("insecure") }
        }
        lines += commands.map { "quote = \(quoted($0))" }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private struct Result { let status: Int32; let output: Data; let error: String }

    /// Startet curl. `feed` liefert optional Upload-Daten, die nach der Konfiguration in die Standardeingabe gehen.
    private func curl(_ arguments: [String], commands: [String] = [], uploadFrom file: FileHandle? = nil,
                      progress: ProgressHandler? = nil, startOffset: Int64 = 0) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        // Bei Uploads liest curl die Daten von der Standardeingabe; die Konfiguration kommt dann aus einer
        // Datei, die nur der Benutzer lesen kann und die sofort wieder gelöscht wird.
        var configURL: URL?
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        if file != nil {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-curl-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: url.path, contents: config(), attributes: [.posixPermissions: 0o600])
            configURL = url
            process.arguments = ["-q", "-K", url.path] + arguments
        } else {
            process.arguments = ["-q", "-K", "-"] + arguments
        }
        defer { if let configURL { try? FileManager.default.removeItem(at: configURL) } }
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        // Nicht `waitUntilExit()`: Das kann hängen, wenn der Prozess von einem anderen Thread beendet wurde.
        let exit = ProcessExit()
        process.terminationHandler = { _ in exit.finished() }
        return try await withTaskCancellationHandler {
            try process.run()
            let writer = stdin.fileHandleForWriting
            writer.ignoresClosedReader()
            // Ausgaben nebenläufig lesen, sonst blockiert curl bei vollen Pipes.
            async let outputData = Task.detached { stdout.fileHandleForReading.readDataToEndOfFile() }.value
            async let errorData = Task.detached { stderr.fileHandleForReading.readDataToEndOfFile() }.value
            if let file {
                var sent = startOffset
                do {
                    while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
                        try Task.checkCancellation()
                        do { try writer.write(contentsOf: chunk) } catch { break } // curl hat abgebrochen; Grund steht in stderr
                        sent += Int64(chunk.count)
                        await progress?(sent)
                    }
                } catch {
                    // Abgebrochen (auch bevor curl lief, dann griff `onCancel` noch nicht) oder Lesefehler: curl beenden
                    // und die Eingabe schließen – sonst wartet curl endlos auf weitere Daten und dieser Aufruf auf curl.
                    if process.isRunning { process.terminate() }
                    try? writer.close()
                    _ = await outputData
                    _ = await errorData
                    await exit.wait()
                    throw error
                }
            } else {
                try? writer.write(contentsOf: config(commands: commands))
            }
            try? writer.close()
            let output = await outputData, error = await errorData
            await exit.wait()
            try Task.checkCancellation()
            return Result(status: process.terminationStatus, output: output, error: String(decoding: error, as: UTF8.self))
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    /// Wiederholt kurze Befehle bei vorübergehenden Störungen. Jeder curl-Aufruf ist eine neue Verbindung;
    /// Server begrenzen Verbindungen pro Adresse oder schließen sie unter Last gelegentlich mitten in der Antwort.
    private func retrying(_ arguments: [String], commands: [String] = []) async throws -> Result {
        var result = try await curl(arguments, commands: commands)
        for attempt in 1...3 where [52, 55, 56].contains(result.status) || result.error.contains(" 421") {
            try await Task.sleep(for: .milliseconds(200 * attempt))
            result = try await curl(arguments, commands: commands)
        }
        return result
    }

    private func check(_ result: Result, path: String) throws {
        guard result.status != 0 else { return }
        let detail = result.error.replacingOccurrences(of: "curl: ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch result.status {
        case 6, 7, 28: throw DodoError.hostUnreachable(host)
        case 67: throw DodoError.authenticationFailed
        case 9, 19, 78: throw DodoError.notFound(path)
        case 35, 51, 53, 58, 59, 60, 64, 77, 83:
            throw DodoError.generic(L("Die verschlüsselte Verbindung (TLS) zu „\(host)“ konnte nicht aufgebaut werden: \(detail)",
                                      "The encrypted (TLS) connection to “\(host)” could not be established: \(detail)"))
        default:
            if detail.contains("550") { throw detail.lowercased().contains("permission") ? DodoError.permissionDenied(path) : DodoError.notFound(path) }
            if detail.contains("530") { throw DodoError.authenticationFailed }
            throw DodoError.generic(L("Der Server hat die Aktion für „\(path)“ abgelehnt (\(detail)).",
                                      "The server refused the action for “\(path)” (\(detail))."))
        }
    }

    /// Führt FTP-Befehle ohne Datenübertragung aus (`quote`), z. B. MKD, DELE, RNFR/RNTO.
    private func quote(_ commands: [String], path: String) async throws {
        // Ein Zeilenumbruch in einem Namen wäre für den Server ein weiterer Befehl.
        guard !commands.contains(where: { $0.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" } }) else {
            throw DodoError.generic(L("„\(path)“ enthält Zeichen, die FTP nicht übertragen kann.",
                                      "“\(path)” contains characters FTP cannot transfer."))
        }
        try check(try await retrying(["--head", url("/", directory: true)], commands: commands), path: path)
    }

    // MARK: RemoteFileSystem

    public func homeDirectory() async throws -> String { "/" }

    /// Ob die Auflistung alle Einträge enthält (MLSD). Die ältere Ausgabe LIST lässt versteckte oft weg.
    public var listsAllEntries: Bool { lock.withLock { supportsMLSD } }

    public func list(_ path: String) async throws -> [FileItem] {
        let directory = RemotePath.normalize(path)
        if lock.withLock({ supportsMLSD }) {
            let result = try await retrying(["-X", "MLSD", url(directory, directory: true)])
            if result.status == 0 {
                return FTPListing.parseMLSD(String(decoding: result.output, as: UTF8.self), directory: directory)
            }
            // 500/502 = Befehl unbekannt: ältere Server kennen MLSD nicht, dann die klassische LIST-Ausgabe lesen.
            guard result.error.contains("500") || result.error.contains("502") || result.error.contains("504") else {
                try check(result, path: path)
                return []
            }
            lock.withLock { supportsMLSD = false }
        }
        let result = try await retrying([url(directory, directory: true)])
        try check(result, path: path)
        return FTPListing.parseList(String(decoding: result.output, as: UTF8.self), directory: directory)
    }

    public func stat(_ path: String) async throws -> FileItem {
        let target = RemotePath.normalize(path)
        if target == "/" { return FileItem(name: "/", path: "/", isDirectory: true) }
        guard let item = try await list(RemotePath.parent(target)).first(where: { $0.path == target }) else {
            throw DodoError.notFound(path)
        }
        return item
    }

    public func createDirectory(_ path: String) async throws { try await quote(["MKD \(RemotePath.normalize(path))"], path: path) }
    public func removeFile(_ path: String) async throws { try await quote(["DELE \(RemotePath.normalize(path))"], path: path) }
    public func removeDirectory(_ path: String) async throws { try await quote(["RMD \(RemotePath.normalize(path))"], path: path) }

    public func rename(from: String, to: String) async throws {
        try await quote(["RNFR \(RemotePath.normalize(from))", "RNTO \(RemotePath.normalize(to))"], path: from)
    }

    public func setPermissions(_ path: String, mode: UInt16) async throws {
        try await quote(["SITE CHMOD \(Permissions.octal(mode)) \(RemotePath.normalize(path))"], path: path)
    }

    public func setModificationDate(_ path: String, date: Date) async throws {
        try await quote(["MFMT \(FTPListing.timestamp(date)) \(RemotePath.normalize(path))"], path: path)
    }

    public func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        if offset == 0 { try? FileManager.default.removeItem(at: localURL) }
        // Fortschritt: curl schreibt direkt in die Datei, wir lesen währenddessen ihre Größe ab.
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if let size = (try? FileManager.default.attributesOfItem(atPath: localURL.path))?[.size] as? NSNumber {
                    await progress(size.int64Value)
                }
            }
        }
        defer { watcher.cancel() }
        let result = try await curl(["-C", String(offset), "-o", localURL.path, url(remotePath)])
        try check(result, path: remotePath)
        if !FileManager.default.fileExists(atPath: localURL.path) {
            FileManager.default.createFile(atPath: localURL.path, contents: nil) // leere Datei: curl legt nichts an
        }
        if let size = (try? FileManager.default.attributesOfItem(atPath: localURL.path))?[.size] as? NSNumber {
            await progress(size.int64Value)
        }
    }

    public func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: localURL) } catch { throw DodoError.localFile(error.localizedDescription) }
        defer { try? file.close() }
        var start: Int64 = 0
        if offset > 0, let remote = try? await stat(remotePath) {
            // FTP schreibt streng der Reihe nach: Was auf dem Server liegt, ist ein lückenloser Anfang der Datei.
            let localSize = ((try? FileManager.default.attributesOfItem(atPath: localURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            if remote.size <= localSize { start = remote.size }
        }
        try file.seek(toOffset: UInt64(start))
        var arguments = ["-T", "-"]
        if start > 0 { arguments.append("--append") }
        arguments.append(url(remotePath))
        let result = try await curl(arguments, uploadFrom: file, progress: progress, startOffset: start)
        try check(result, path: remotePath)
    }
}

/// Wartet ohne Run-Loop auf das Ende eines Prozesses.
final class ProcessExit: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func finished() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            done = true
            defer { waiters.removeAll() }
            return waiters
        }
        pending.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let already = lock.withLock { () -> Bool in
                if !done { waiters.append(continuation) }
                return done
            }
            if already { continuation.resume() }
        }
    }
}

/// Liest Verzeichnislisten von FTP-Servern. Reine Funktionen, daher ohne Server testbar.
public enum FTPListing {
    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.string(from: date)
    }

    /// MLSD (RFC 3659): `type=file;size=12;modify=20261117181500;UNIX.mode=0644; name`
    public static func parseMLSD(_ text: String, directory: String) -> [FileItem] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let separator = line.range(of: "; ") ?? line.range(of: " ") else { return nil }
            let name = String(line[separator.upperBound...])
            var facts: [String: String] = [:]
            for fact in line[..<separator.lowerBound].split(separator: ";") {
                let parts = fact.split(separator: "=", maxSplits: 1)
                if parts.count == 2 { facts[parts[0].lowercased()] = String(parts[1]) }
            }
            let type = facts["type"]?.lowercased() ?? "file"
            guard !name.isEmpty, name != ".", name != "..", type != "cdir", type != "pdir" else { return nil }
            return FileItem(name: name, path: RemotePath.join(directory, name),
                            isDirectory: type == "dir", isSymlink: type.hasPrefix("os.unix=slink") || type.hasPrefix("os.unix=symlink"),
                            size: Int64(facts["size"] ?? facts["sizd"] ?? "") ?? 0,
                            modified: facts["modify"].flatMap { formatter.date(from: String($0.prefix(14))) },
                            permissions: facts["unix.mode"].flatMap { UInt16($0, radix: 8) }.map { $0 & 0o7777 })
        }
    }

    /// Klassische `ls -l`-Ausgabe: `-rw-r--r--   1 user group     1234 Nov 17 18:15 name`
    public static func parseList(_ text: String, directory: String, now: Date = Date()) -> [FileItem] {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return text.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = String(rawLine)
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 9, let kind = fields[0].first, "-dl".contains(kind), fields[0].count >= 10 else { return nil }
            // Der Name ist alles nach dem achten Feld – er darf Leerzeichen enthalten.
            var rest = Substring(line)
            for _ in 0..<8 {
                rest = rest.drop(while: { $0 == " " })
                rest = rest.drop(while: { $0 != " " })
            }
            var name = String(rest.dropFirst())
            if kind == "l", let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
            guard !name.isEmpty, name != ".", name != ".." else { return nil }

            var mode: UInt16 = 0
            for (index, character) in fields[0].dropFirst().prefix(9).enumerated() where character != "-" {
                mode |= 1 << UInt16(8 - index)
            }
            var components = DateComponents()
            components.month = (months.firstIndex(of: fields[5].lowercased()) ?? 0) + 1
            components.day = Int(fields[6])
            if fields[7].contains(":") {
                let time = fields[7].split(separator: ":")
                components.hour = Int(time[0]); components.minute = time.count > 1 ? Int(time[1]) : 0
                components.year = calendar.component(.year, from: now)
                // Ohne Jahresangabe meint der Server die letzten zwölf Monate.
                if let date = calendar.date(from: components), date > now.addingTimeInterval(86_400) {
                    components.year = components.year! - 1
                }
            } else {
                components.year = Int(fields[7])
            }
            return FileItem(name: name, path: RemotePath.join(directory, name), isDirectory: kind == "d", isSymlink: kind == "l",
                            size: Int64(fields[4]) ?? 0, modified: calendar.date(from: components), permissions: mode)
        }
    }
}

public extension FileHandle {
    /// Schreiben in eine Leitung, deren Leser schon beendet ist (curl oder ssh hat aufgegeben), soll einen Fehler
    /// liefern statt das ganze Programm mit SIGPIPE zu beenden.
    func ignoresClosedReader() {
        _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1)
    }
}
