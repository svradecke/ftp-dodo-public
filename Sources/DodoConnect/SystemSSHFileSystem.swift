import Foundation
import DodoCore

/// Eine Rückfrage des System-ssh an den Nutzer (Passwort, Passphrase, Einmalcode, Host-Key-Bestätigung).
public struct SSHPromptRequest: Sendable {
    public enum Kind: Sendable { case secret, confirm, info }
    public let kind: Kind
    public let text: String
}

/// Beantwortet eine Rückfrage; `nil` = abbrechen. Bei `confirm` bedeutet jede Antwort außer `nil` „ja“.
public typealias SSHPromptHandler = @Sendable (SSHPromptRequest) async -> String?

/// SFTP über das OpenSSH des Systems (`/usr/bin/ssh -s sftp`).
///
/// Entscheidung: Die eingebaute Swift-Bibliothek kennt weder Tastatur-interaktive Anmeldung (2FA) noch SSH-Agent,
/// Sicherheitsschlüssel oder RSA mit SHA-2. OpenSSH kann das alles und liest zusätzlich `~/.ssh/config` (ProxyJump,
/// Aliase) und `~/.ssh/known_hosts`. Hier läuft deshalb nur der SFTP-Teil selbst (Protokollversion 3) in Swift über
/// die Standardein-/ausgabe des ssh-Prozesses; Anmeldung und Verschlüsselung übernimmt OpenSSH.
public final class SystemSSHFileSystem: RemoteFileSystem, @unchecked Sendable {
    public let isEncrypted = true

    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let askpass: AskpassServer
    /// Argumente für einen zweiten ssh-Aufruf, der die bestehende Anmeldung mitbenutzt (für Prüfsummen).
    private let commandArguments: [String]
    private let lock = NSLock()
    private var nextID: UInt32 = 1
    private var pending: [UInt32: CheckedContinuation<(UInt8, Data), Error>] = [:]
    private var closedError: Error?
    private var stderrText = ""
    private let writeLock = NSLock()

    private static let chunkSize = 32_768
    private static let window = 16

    private init(process: Process, input: FileHandle, output: FileHandle, askpass: AskpassServer, commandArguments: [String]) {
        self.process = process; self.input = input; self.output = output; self.askpass = askpass
        self.commandArguments = commandArguments
    }

    // MARK: Verbindung

    /// - Parameter knownHostsFile: abweichende Datei für bekannte Server; `nil` = `~/.ssh/known_hosts` wie im Terminal.
    /// - Parameter strictHostKeys: nur schon bekannte Server – auch wenn `~/.ssh/config` neue ohne Rückfrage annähme.
    public static func connect(host: String, port: Int, username: String, identityFile: String?, knownHostsFile: String? = nil,
                               strictHostKeys: Bool = false, prompt: @escaping SSHPromptHandler) async throws -> SystemSSHFileSystem {
        let askpass = try AskpassServer(handler: prompt)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        // Diese Verbindung ist zugleich „Master“: Weitere Aufrufe (Prüfsumme) laufen ohne neue Anmeldung darüber.
        let controlPath = askpass.controlPath
        var arguments = ["-s", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3",
                         "-o", "NumberOfPasswordPrompts=2", "-o", "ControlMaster=yes", "-o", "ControlPath=\(controlPath)",
                         "-o", "ControlPersist=no"]
        var commandArguments = ["-o", "ControlMaster=no", "-o", "ControlPath=\(controlPath)", "-o", "BatchMode=yes",
                                "-o", "ConnectTimeout=15"]
        // Angaben auf der Befehlszeile gehen denen aus ~/.ssh/config vor.
        if strictHostKeys {
            let strict = ["-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no"]
            arguments += strict
            // Auch der zweite Aufruf (Prüfsumme): Ist die gemeinsame Verbindung weg, baut er eine neue auf.
            commandArguments.insert(contentsOf: strict, at: 0)
        }
        // Nur abweichende Angaben übergeben – sonst gelten Port und Benutzer aus ~/.ssh/config.
        if port != 22 { arguments += ["-p", String(port)]; commandArguments += ["-p", String(port)] }
        if !username.isEmpty { arguments += ["-l", username]; commandArguments += ["-l", username] }
        commandArguments += ["--", host]
        if let identityFile, !identityFile.isEmpty {
            arguments += ["-i", (identityFile as NSString).expandingTildeInPath]
        }
        if let knownHostsFile {
            arguments += ["-o", "UserKnownHostsFile=\(knownHostsFile)"]
            commandArguments.insert(contentsOf: ["-o", "UserKnownHostsFile=\(knownHostsFile)"], at: 0)
        }
        arguments += ["--", host, "sftp"]
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["SSH_ASKPASS"] = askpass.helperPath
        environment["SSH_ASKPASS_REQUIRE"] = "force"
        environment["DODO_ASKPASS_SOCKET"] = askpass.socketPath
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        stdin.fileHandleForWriting.ignoresClosedReader()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        do { try process.run() } catch {
            askpass.stop()
            throw DodoError.generic(L("ssh konnte nicht gestartet werden: \(error.localizedDescription)",
                                      "Could not start ssh: \(error.localizedDescription)"))
        }
        let fs = SystemSSHFileSystem(process: process, input: stdin.fileHandleForWriting,
                                     output: stdout.fileHandleForReading, askpass: askpass,
                                     commandArguments: commandArguments)
        fs.startReading(stderr: stderr.fileHandleForReading)
        do {
            // INIT: Version 3. Die Antwort kommt erst, wenn die Anmeldung durch ist – also ggf. nach Rückfragen.
            let (type, _) = try await fs.send(type: 1, payload: Wire.uint32(3))
            guard type == 2 else { throw DodoError.generic(L("Unerwartete Antwort des Servers.", "Unexpected response from the server.")) }
            return fs
        } catch {
            await fs.disconnect()
            throw fs.connectionError(host: host) ?? error
        }
    }

    /// Deutet die Fehlermeldung von ssh.
    private func connectionError(host: String) -> DodoError? {
        let text = lock.withLock { stderrText }
        if text.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") { return .hostKeyChanged(host) }
        if text.contains("Host key verification failed") { return .hostKeyRejected }
        if text.contains("Permission denied") || text.contains("Too many authentication failures") { return .authenticationFailed }
        if text.contains("Could not resolve hostname") || text.contains("Connection refused") || text.contains("timed out")
            || text.contains("No route to host") || text.contains("Network is unreachable") { return .hostUnreachable(host) }
        let last = text.split(separator: "\n").last.map(String.init) ?? ""
        return last.isEmpty ? nil : .generic(L("Verbindung fehlgeschlagen: \(last)", "Connection failed: \(last)"))
    }

    public var isConnected: Bool { process.isRunning && lock.withLock { closedError == nil } }

    public func disconnect() async {
        fail(DodoError.connectionLost)
        try? input.close()
        if process.isRunning { process.terminate() }
        askpass.stop()
    }

    // MARK: Paketebene

    private func startReading(stderr: FileHandle) {
        stderr.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { handle.readabilityHandler = nil; return }
            self.lock.withLock { self.stderrText += String(decoding: data, as: UTF8.self) }
        }
        let output = self.output
        Thread.detachNewThread { [weak self] in
            var buffer = Data()
            while true {
                let chunk = output.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while buffer.count >= 4 {
                    let length = Int(buffer.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
                    guard buffer.count >= 4 + length, length >= 1 else { break }
                    let packet = buffer.subdata(in: (buffer.startIndex + 4)..<(buffer.startIndex + 4 + length))
                    buffer.removeFirst(4 + length)
                    self?.dispatch(packet)
                }
            }
            self?.fail(DodoError.connectionLost)
        }
    }

    private func dispatch(_ packet: Data) {
        let type = packet[packet.startIndex]
        var body = packet.dropFirst()
        // VERSION trägt keine Anfragenummer; sie gehört zur INIT-Anfrage (Nummer 0).
        var id: UInt32 = 0
        if type != 2 {
            guard body.count >= 4 else { return }
            id = body.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            body = body.dropFirst(4)
        }
        let continuation = lock.withLock { pending.removeValue(forKey: id) }
        continuation?.resume(returning: (type, Data(body)))
    }

    private func fail(_ error: Error) {
        let waiting = lock.withLock { () -> [CheckedContinuation<(UInt8, Data), Error>] in
            if closedError == nil { closedError = error }
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        waiting.forEach { $0.resume(throwing: error) }
    }

    /// Sendet ein Paket und wartet auf die Antwort. `id == nil` nur für INIT.
    private func send(type: UInt8, payload: Data) async throws -> (UInt8, Data) {
        try await withCheckedThrowingContinuation { continuation in
            var packet = Data()
            let id: UInt32
            let isInit = type == 1
            do {
                id = try lock.withLock {
                    if let closedError { throw closedError }
                    let value: UInt32 = isInit ? 0 : nextID
                    if !isInit { nextID &+= 1; if nextID == 0 { nextID = 1 } }
                    pending[value] = continuation
                    return value
                }
            } catch {
                continuation.resume(throwing: error)
                return
            }
            let bodyLength = 1 + (isInit ? 0 : 4) + payload.count
            packet.append(Wire.uint32(UInt32(bodyLength)))
            packet.append(type)
            if !isInit { packet.append(Wire.uint32(id)) }
            packet.append(payload)
            do {
                try writeLock.withLock { try input.write(contentsOf: packet) }
            } catch {
                let waiting = lock.withLock { pending.removeValue(forKey: id) }
                waiting?.resume(throwing: DodoError.connectionLost)
            }
        }
    }

    private func request(_ type: UInt8, _ payload: Data, path: String) async throws -> (UInt8, Data) {
        let (replyType, body) = try await send(type: type, payload: payload)
        if replyType == 101 { // STATUS
            var reader = Wire.Reader(body)
            let code = try reader.uint32()
            let message = (try? reader.string()) ?? ""
            switch code {
            case 0, 1: return (replyType, body) // OK bzw. EOF wertet der Aufrufer aus
            case 2: throw DodoError.notFound(path)
            case 3: throw DodoError.permissionDenied(path)
            case 6, 7: throw DodoError.connectionLost
            case 8: throw DodoError.unsupported(L("Diese Aktion", "This action"))
            default:
                let detail = message.isEmpty ? "" : " (\(message))"
                throw DodoError.generic(L("Der Server hat die Aktion für „\(path)“ abgelehnt\(detail).",
                                          "The server refused the action for “\(path)”\(detail)."))
            }
        }
        return (replyType, body)
    }

    private func statusCode(_ body: Data) -> UInt32 { (try? Wire.Reader(body).peekUInt32()) ?? 4 }

    // MARK: RemoteFileSystem

    public func homeDirectory() async throws -> String {
        let (type, body) = try await request(16, Wire.string("."), path: ".")
        guard type == 104 else { throw DodoError.generic("realpath") }
        var reader = Wire.Reader(body)
        _ = try reader.uint32()
        return try reader.string()
    }

    public func list(_ path: String) async throws -> [FileItem] {
        let (type, body) = try await request(11, Wire.string(path), path: path)
        guard type == 102 else { throw DodoError.notFound(path) }
        let handle = try Wire.firstBlob(body)
        var items: [FileItem] = []
        while true {
            let (replyType, reply) = try await request(12, Wire.data(handle), path: path)
            guard replyType == 104 else { break } // STATUS EOF
            var reader = Wire.Reader(reply)
            let count = try reader.uint32()
            for _ in 0..<count {
                let name = try reader.string()
                _ = try reader.string() // "ls -l"-Zeile, ungenutzt
                let attributes = try reader.attributes()
                if name == "." || name == ".." { continue }
                items.append(attributes.item(name: name, path: RemotePath.join(path, name)))
            }
        }
        _ = try? await request(4, Wire.data(handle), path: path)
        // Symlinks auf Verzeichnisse sollen sich wie Verzeichnisse öffnen lassen.
        for index in items.indices where items[index].isSymlink {
            if let target = try? await stat(items[index].path) {
                items[index].isDirectory = target.isDirectory
                items[index].size = target.size
            }
        }
        return items
    }

    public func stat(_ path: String) async throws -> FileItem {
        let (type, body) = try await request(17, Wire.string(path), path: path)
        guard type == 105 else { throw DodoError.notFound(path) }
        var reader = Wire.Reader(body)
        return try reader.attributes().item(name: RemotePath.lastComponent(path), path: RemotePath.normalize(path))
    }

    public func createDirectory(_ path: String) async throws {
        _ = try await request(14, Wire.string(path) + Wire.uint32(0), path: path)
    }

    public func removeFile(_ path: String) async throws { _ = try await request(13, Wire.string(path), path: path) }
    public func removeDirectory(_ path: String) async throws { _ = try await request(15, Wire.string(path), path: path) }

    /// Lässt den Server die SHA-256-Summe berechnen – über die bestehende Anmeldung, ohne neue Rückfragen.
    /// Erlaubt das Konto keine Befehle (reines SFTP), gibt es keine Prüfsumme.
    public func serverChecksum(_ path: String) async throws -> FileChecksum? {
        guard FileManager.default.fileExists(atPath: askpass.controlPath) else { return nil }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        command.arguments = commandArguments + [FileChecksum.sha256Command(for: path)]
        let stdout = Pipe()
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = stdout
        command.standardError = FileHandle.nullDevice
        let exit = ProcessExit()
        command.terminationHandler = { _ in exit.finished() }
        return try await withTaskCancellationHandler {
            try command.run()
            let output = await Task.detached { stdout.fileHandleForReading.readDataToEndOfFile() }.value
            await exit.wait()
            try Task.checkCancellation()
            return FileChecksum.parseSHA256Output(String(decoding: output, as: UTF8.self))
        } onCancel: {
            if command.isRunning { command.terminate() }
        }
    }

    public func rename(from: String, to: String) async throws {
        _ = try await request(18, Wire.string(from) + Wire.string(to), path: from)
    }

    public func setPermissions(_ path: String, mode: UInt16) async throws {
        _ = try await request(9, Wire.string(path) + Wire.uint32(0x4) + Wire.uint32(UInt32(mode & 0o7777)), path: path)
    }

    public func setModificationDate(_ path: String, date: Date) async throws {
        let seconds = UInt32(max(0, date.timeIntervalSince1970))
        _ = try await request(9, Wire.string(path) + Wire.uint32(0x8) + Wire.uint32(seconds) + Wire.uint32(seconds), path: path)
    }

    private func open(_ path: String, flags: UInt32) async throws -> Data {
        let (type, body) = try await request(3, Wire.string(path) + Wire.uint32(flags) + Wire.uint32(0), path: path)
        guard type == 102 else { throw DodoError.notFound(path) }
        return try Wire.firstBlob(body)
    }

    public func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let handle = try await open(remotePath, flags: 0x1)
        defer { Task { _ = try? await self.request(4, Wire.data(handle), path: remotePath) } }
        let fm = FileManager.default
        if offset == 0 || !fm.fileExists(atPath: localURL.path) {
            guard fm.createFile(atPath: localURL.path, contents: nil) else {
                throw DodoError.localFile(L("„\(localURL.path)“ kann nicht angelegt werden.", "Cannot create “\(localURL.path)”."))
            }
        }
        let file = try FileHandle(forWritingTo: localURL)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(offset))
        try file.seek(toOffset: UInt64(offset))
        var position = offset
        let chunk = Self.chunkSize
        while true {
            try Task.checkCancellation()
            let start = position
            let parts = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                for index in 0..<Self.window {
                    group.addTask { (index, try await self.readFully(handle, offset: UInt64(start) + UInt64(index * chunk), length: chunk, path: remotePath)) }
                }
                var result = [Data?](repeating: nil, count: Self.window)
                for try await (index, data) in group { result[index] = data }
                return result.compactMap { $0 }
            }
            var reachedEnd = false
            for part in parts {
                if !part.isEmpty {
                    try file.write(contentsOf: part)
                    position += Int64(part.count)
                }
                if part.count < chunk { reachedEnd = true; break }
            }
            await progress(position)
            if reachedEnd { break }
        }
    }

    private func readFully(_ handle: Data, offset: UInt64, length: Int, path: String) async throws -> Data {
        var result = Data()
        while result.count < length {
            let payload = Wire.data(handle) + Wire.uint64(offset + UInt64(result.count)) + Wire.uint32(UInt32(length - result.count))
            let (type, body) = try await request(5, payload, path: path)
            guard type == 103 else { break } // STATUS EOF
            let data = try Wire.firstBlob(body)
            if data.isEmpty { break }
            result.append(data)
        }
        return result
    }

    public func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: localURL) } catch { throw DodoError.localFile(error.localizedDescription) }
        defer { try? file.close() }
        // WRITE | CREAT, bei neuem Upload zusätzlich TRUNC
        let handle = try await open(remotePath, flags: offset == 0 ? 0x2 | 0x8 | 0x10 : 0x2 | 0x8)
        do {
            try file.seek(toOffset: UInt64(offset))
            var position = offset
            let chunk = Self.chunkSize
            while true {
                try Task.checkCancellation()
                guard let data = try file.read(upToCount: chunk * Self.window), !data.isEmpty else { break }
                let start = position
                try await withThrowingTaskGroup(of: Void.self) { group in
                    var index = 0
                    while index < data.count {
                        let slice = data.subdata(in: (data.startIndex + index)..<(data.startIndex + min(index + chunk, data.count)))
                        let payload = Wire.data(handle) + Wire.uint64(UInt64(start) + UInt64(index)) + Wire.data(slice)
                        group.addTask { _ = try await self.request(6, payload, path: remotePath) }
                        index += chunk
                    }
                    try await group.waitForAll()
                }
                position += Int64(data.count)
                await progress(position)
            }
            _ = try await request(4, Wire.data(handle), path: remotePath)
        } catch {
            _ = try? await request(4, Wire.data(handle), path: remotePath)
            throw error
        }
    }
}

/// Kodierung der SFTP-Datentypen (Netzwerk-Byte-Reihenfolge).
enum Wire {
    static func uint32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    static func uint64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    static func data(_ value: Data) -> Data { uint32(UInt32(value.count)) + value }
    static func string(_ value: String) -> Data { data(Data(value.utf8)) }
    static func firstBlob(_ body: Data) throws -> Data {
        var reader = Reader(body)
        return try reader.data()
    }

    struct Attributes {
        var size: UInt64?
        var permissions: UInt32?
        var modified: Date?

        func item(name: String, path: String) -> FileItem {
            let type = permissions.map { $0 & 0o170000 }
            return FileItem(name: name, path: path, isDirectory: type == 0o040000, isSymlink: type == 0o120000,
                            size: Int64(size ?? 0), modified: modified, permissions: permissions.map { UInt16($0 & 0o7777) })
        }
    }

    struct Reader {
        private var bytes: Data
        init(_ data: Data) { bytes = data }

        struct Truncated: Error {}

        mutating func take(_ count: Int) throws -> Data {
            guard bytes.count >= count else { throw Truncated() }
            let result = bytes.prefix(count)
            bytes = bytes.dropFirst(count)
            return Data(result)
        }
        func peekUInt32() throws -> UInt32 {
            guard bytes.count >= 4 else { throw Truncated() }
            return bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        mutating func uint32() throws -> UInt32 { try take(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        mutating func uint64() throws -> UInt64 { try take(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        mutating func data() throws -> Data { try take(Int(try uint32())) }
        mutating func string() throws -> String { String(decoding: try data(), as: UTF8.self) }

        mutating func attributes() throws -> Attributes {
            let flags = try uint32()
            var result = Attributes()
            if flags & 0x1 != 0 { result.size = try uint64() }
            if flags & 0x2 != 0 { _ = try uint32(); _ = try uint32() }
            if flags & 0x4 != 0 { result.permissions = try uint32() }
            if flags & 0x8 != 0 {
                _ = try uint32()
                result.modified = Date(timeIntervalSince1970: TimeInterval(try uint32()))
            }
            if flags & 0x8000_0000 != 0 {
                for _ in 0..<(try uint32()) { _ = try data(); _ = try data() }
            }
            return result
        }
    }
}

/// Nimmt Rückfragen von ssh entgegen. ssh startet dafür das kleine Hilfsskript (`SSH_ASKPASS`), das die Frage über
/// einen lokalen Unix-Socket an die App reicht. So erscheinen Passwort- und 2FA-Abfragen als App-Dialog, und ein im
/// Schlüsselbund gespeichertes Passwort muss nie als Argument oder Umgebungsvariable an einen Prozess gehen.
final class AskpassServer: @unchecked Sendable {
    let socketPath: String
    let helperPath: String
    /// Socket, über den weitere ssh-Aufrufe die bestehende Verbindung mitbenutzen.
    var controlPath: String { directory.appendingPathComponent("cm").path }
    private let directory: URL
    private let descriptor: Int32
    private let handler: SSHPromptHandler
    private var stopped = false
    private let lock = NSLock()

    init(handler: @escaping SSHPromptHandler) throws {
        self.handler = handler
        // Kurzer Pfad: Unix-Sockets erlauben nur rund 100 Zeichen.
        directory = URL(fileURLWithPath: "/tmp/dodo-\(getuid())-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        socketPath = directory.appendingPathComponent("ask.sock").path
        helperPath = directory.appendingPathComponent("askpass.sh").path
        let script = """
        #!/bin/sh
        # Reicht eine Rückfrage von ssh an ftp-dodo weiter. Antwort: "OK<text>" oder "NO".
        prompt=$(printf '%s' "$1" | /usr/bin/base64 | /usr/bin/tr -d '\\n')
        reply=$(printf '%s\\n%s\\n' "${SSH_ASKPASS_PROMPT:-secret}" "$prompt" | /usr/bin/nc -U "$DODO_ASKPASS_SOCKET") || exit 1
        case "$reply" in
          OK*) printf '%s\\n' "${reply#OK}"; exit 0 ;;
          *) exit 1 ;;
        esac

        """
        try script.write(toFile: helperPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperPath)

        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw DodoError.generic("socket") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw DodoError.generic("socket path") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(descriptor, 4) == 0 else {
            close(descriptor)
            throw DodoError.generic("bind")
        }
        chmod(socketPath, 0o600)
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    }

    private func acceptLoop() {
        while true {
            let client = accept(descriptor, nil, nil)
            if client < 0 { return }
            Thread.detachNewThread { [handler] in
                var received = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                // Zwei Zeilen: Art der Frage, dann der Text (Base64, weil er Zeilenumbrüche enthalten kann).
                while received.filter({ $0 == 0x0A }).count < 2 {
                    let count = read(client, &buffer, buffer.count)
                    if count <= 0 { break }
                    received.append(buffer, count: count)
                }
                let lines = String(decoding: received, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
                let hint = lines.first.map(String.init) ?? "secret"
                let text = lines.count > 1 ? Data(base64Encoded: String(lines[1])).map { String(decoding: $0, as: UTF8.self) } ?? "" : ""
                // Die Host-Key-Frage („… (yes/no/[fingerprint])?“) kommt ohne Kennzeichnung und erwartet ein getipptes „yes“.
                let isQuestion = hint == "confirm" || text.contains("(yes/no")
                let kind: SSHPromptRequest.Kind = isQuestion ? .confirm : hint == "none" ? .info : .secret
                let semaphore = DispatchSemaphore(value: 0)
                var answer: String?
                Task {
                    answer = await handler(SSHPromptRequest(kind: kind, text: text))
                    semaphore.signal()
                }
                semaphore.wait()
                var reply = "NO\n"
                if let answer { reply = "OK" + (kind == .confirm ? "yes" : answer) + "\n" }
                _ = reply.withCString { write(client, $0, strlen($0)) }
                close(client)
            }
        }
    }

    func stop() {
        let already = lock.withLock { () -> Bool in defer { stopped = true }; return stopped }
        guard !already else { return }
        close(descriptor)
        try? FileManager.default.removeItem(at: directory)
    }
}
