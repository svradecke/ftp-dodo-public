import Foundation
import DodoCore
import DodoConnect

/// Startet den Server auf der Standardein- und -ausgabe – der Aufruf `dodo mcp`.
public enum McpStdio {
    /// Längste angenommene Nachricht.
    private static let maxLine = 8_000_000

    public static func run(db: DodoDatabase, version: String) async {
        // Die Standardausgabe gehört allein dem Protokoll. Was Bibliotheken sonst dorthin schreiben, geht ab
        // jetzt auf die Fehlerausgabe.
        let channel = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        signal(SIGPIPE, SIG_IGN)
        let output = Output(descriptor: channel)
        let toolbox = McpToolbox(db: db, connector: connector(db: db, secrets: KeychainStore()))
        let server = McpServer(toolbox: toolbox, version: version) { output.write($0) }

        let lines = AsyncStream<Data> { continuation in
            Thread.detachNewThread {
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let count = read(STDIN_FILENO, &chunk, chunk.count)
                    if count <= 0 { break }
                    let searched = buffer.count
                    buffer.append(contentsOf: chunk[0..<count])
                    var from = buffer.startIndex + searched
                    while let newline = buffer[from...].firstIndex(of: 0x0A) {
                        let line = Data(buffer[buffer.startIndex..<newline])
                        buffer = Data(buffer[(newline + 1)...])
                        from = buffer.startIndex
                        if !line.isEmpty { continuation.yield(line) }
                    }
                    if buffer.count > maxLine { break }
                }
                continuation.finish()
            }
        }
        for await line in lines { await server.receive(line) }
        await server.shutdown()
    }

    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private let descriptor: Int32
        init(descriptor: Int32) { self.descriptor = descriptor }

        func write(_ message: Data) {
            lock.withLock {
                var data = message
                data.append(0x0A)
                data.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let written = Darwin.write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                        if written <= 0 { return }
                        offset += written
                    }
                }
            }
        }
    }

    /// Verbindet wie die App, aber ohne jede Rückfrage: kein neuer Server-Schlüssel, keine Einmalcodes.
    public static func connector(db: DodoDatabase, secrets: SecretStore) -> McpConnector {
        { bookmark in
            let policy = HostKeyPolicy(store: ReadOnlyHosts(store: db)) { _ in false }
            let stored = ((try? secrets.secret(for: bookmark.keychainAccount)) ?? nil) ?? ""
            let offered = Once()
            do {
                return try await ConnectionFactory.connect(bookmark: bookmark, secrets: secrets, hostKeyPolicy: policy,
                                                           strictSSHHostKeys: true) { request in
                    switch request.kind {
                    case .info: return ""
                    case .confirm: return nil
                    case .secret:
                        // Das gespeicherte Passwort bzw. die Passphrase höchstens einmal anbieten.
                        let text = request.text.lowercased()
                        guard !stored.isEmpty, text.contains("password") || text.contains("passphrase"), offered.first() else { return nil }
                        return stored
                    }
                }
            } catch {
                if bookmark.kind == .sftp, bookmark.authMethod == .systemSSH, (error as? DodoError) == .authenticationFailed {
                    throw McpError(L("Anmeldung über System-SSH fehlgeschlagen. Einmalcodes und andere Rückfragen kann die KI-Schnittstelle nicht beantworten.",
                                     "System SSH sign-in failed. The AI interface cannot answer one-time codes or other prompts."))
                }
                throw error
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool {
            lock.withLock {
                defer { used = true }
                return !used
            }
        }
    }
}

/// Bekannte Server nur lesen: Die Schnittstelle vertraut nie von sich aus.
struct ReadOnlyHosts: KnownHostsStore {
    let store: KnownHostsStore
    func knownHost(host: String, port: Int) throws -> KnownHost? { try store.knownHost(host: host, port: port) }
    func trust(_ host: KnownHost) throws { throw DodoError.hostKeyRejected }
    func forget(host: String, port: Int) throws {}
    func allKnownHosts() throws -> [KnownHost] { try store.allKnownHosts() }
}
