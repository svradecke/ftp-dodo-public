import Foundation
import CryptoKit
import Citadel
import NIOCore
import NIOSSH
import Logging
import DodoCore

public struct SFTPCredentials: Sendable {
    public var username: String
    /// Passwort (bei Passwort-Anmeldung) bzw. Passphrase des Schlüssels.
    public var secret: String?
    public var privateKeyPath: String?

    public init(username: String, secret: String? = nil, privateKeyPath: String? = nil) {
        self.username = username; self.secret = secret; self.privateKeyPath = privateKeyPath
    }
}

/// SFTP über SSH auf Basis von Citadel (reines Swift, SwiftNIO SSH).
/// Entscheidung: keine C-Bibliothek (libssh2), damit die App ohne Fremd-Toolchains baut.
public final class SFTPFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let client: SSHClient
    private let sftp: SFTPClient

    /// Größe eines SFTP-Pakets. 32 000 ist die Grenze, die swift-nio-ssh zuverlässig in ein Kanalfenster bringt.
    private static let chunkSize = 32_000
    /// So viele Pakete sind gleichzeitig unterwegs (Pipelining) – das macht SFTP erst schnell.
    private static let window = 8

    public let isEncrypted = true

    private init(client: SSHClient, sftp: SFTPClient) {
        self.client = client
        self.sftp = sftp
    }

    // MARK: Verbindung

    public static func connect(host: String, port: Int, credentials: SFTPCredentials, hostKeyPolicy: HostKeyPolicy) async throws -> SFTPFileSystem {
        let store = hostKeyPolicy.store
        // Fehler in den Zugangsdaten (Schlüsseldatei, Passphrase) zuerst melden – noch vor jedem Netzwerkzugriff.
        _ = try authentication(for: credentials)
        // Unbekannter Server: Schlüssel vorab abholen und den Nutzer ohne Zeitdruck fragen.
        if (try? store.knownHost(host: host, port: port)) == nil,
           let presented = try? await HostKeyProbe.fetch(host: host, port: port) {
            try await hostKeyPolicy.check(host: host, port: port, keyType: presented.keyType, fingerprint: presented.fingerprint)
        }
        do {
            return try await attempt(host: host, port: port, credentials: credentials, store: store)
        } catch let HostKeyPending.needsDecision(presented) {
            // Der Server zeigt einen anderen Schlüssel als gespeichert (oder die Vorab-Abfrage war nicht möglich).
            try await hostKeyPolicy.check(host: host, port: port, keyType: presented.keyType, fingerprint: presented.fingerprint)
            do {
                return try await attempt(host: host, port: port, credentials: credentials, store: store)
            } catch HostKeyPending.needsDecision {
                throw DodoError.hostKeyChanged(host)
            }
        }
    }

    private enum HostKeyPending: Error { case needsDecision(HostKeyDelegate.Presented) }

    /// Die SSH-Bibliothek schreibt jede Anfrage samt Pfad in die Konsole. Das gehört weder in Skriptausgaben noch
    /// ins Systemprotokoll – unser eigenes Protokoll (`ActivityLog`) zeigt, was der Nutzer wissen muss.
    private static let silenceLibraryLogging: Void = {
        LoggingSystem.bootstrap { _ in SwiftLogNoOpLogHandler() }
    }()

    private static func attempt(host: String, port: Int, credentials: SFTPCredentials, store: KnownHostsStore) async throws -> SFTPFileSystem {
        _ = silenceLibraryLogging
        let auth = try authentication(for: credentials)
        let delegate = HostKeyDelegate(host: host, port: port, store: store)
        do {
            let client = try await SSHClient.connect(host: host, port: port, authenticationMethod: auth,
                                                     hostKeyValidator: .custom(delegate), reconnect: .never,
                                                     connectTimeout: .seconds(15))
            do {
                let sftp = try await client.openSFTP()
                return SFTPFileSystem(client: client, sftp: sftp)
            } catch {
                try? await client.close()
                throw error
            }
        } catch {
            if let presented = delegate.pending { throw HostKeyPending.needsDecision(presented) }
            let mapped = mapError(error, host: host)
            if (mapped as? DodoError) == .authenticationFailed, usesRSAKey(credentials) { throw DodoError.rsaKeyRejected }
            throw mapped
        }
    }

    private static func usesRSAKey(_ credentials: SFTPCredentials) -> Bool {
        guard let path = credentials.privateKeyPath, !path.isEmpty,
              let text = try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8) else { return false }
        return (try? SSHKeyDetection.detectPrivateKeyType(from: text)) == .rsa
    }

    static func authentication(for credentials: SFTPCredentials) throws -> SSHAuthenticationMethod {
        guard let keyPath = credentials.privateKeyPath, !keyPath.isEmpty else {
            return .passwordBased(username: credentials.username, password: credentials.secret ?? "")
        }
        let expanded = (keyPath as NSString).expandingTildeInPath
        guard let keyText = try? String(contentsOfFile: expanded, encoding: .utf8) else {
            throw DodoError.keyFileUnreadable(keyPath)
        }
        let passphrase = credentials.secret.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
        let type: SSHKeyType
        do { type = try SSHKeyDetection.detectPrivateKeyType(from: keyText) } catch { throw DodoError.keyFormatUnsupported }
        do {
            switch type {
            case .ed25519:
                return .ed25519(username: credentials.username,
                                privateKey: try Curve25519.Signing.PrivateKey(sshEd25519: keyText, decryptionKey: passphrase))
            case .rsa:
                return .rsa(username: credentials.username,
                            privateKey: try Insecure.RSA.PrivateKey(sshRsa: keyText, decryptionKey: passphrase))
            default:
                throw DodoError.keyFormatUnsupported
            }
        } catch let error as DodoError {
            throw error
        } catch {
            // Citadel meldet eine falsche oder fehlende Passphrase nur als allgemeinen Parserfehler.
            throw keyText.contains("ENCRYPTED") || passphrase != nil || isEncryptedOpenSSHKey(keyText)
                ? DodoError.keyPassphraseWrong : DodoError.keyFormatUnsupported
        }
    }

    /// OpenSSH-Schlüssel tragen die Verschlüsselung im Base64-Körper: "none" bei ungeschützten Schlüsseln.
    private static func isEncryptedOpenSSHKey(_ text: String) -> Bool {
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body) else { return false }
        return data.range(of: Data("aes".utf8)) != nil || data.range(of: Data("bcrypt".utf8)) != nil
    }

    public func disconnect() async {
        try? await sftp.close()
        try? await client.close()
    }

    public var isConnected: Bool { client.isConnected && sftp.isActive }

    // MARK: Verzeichnisse und Attribute

    public func homeDirectory() async throws -> String {
        try await run(".") { try await self.sftp.getRealPath(atPath: ".") }
    }

    public func list(_ path: String) async throws -> [FileItem] {
        let names = try await run(path) { try await self.sftp.listDirectory(atPath: path) }
        var items: [FileItem] = []
        for component in names.flatMap(\.components) where component.filename != "." && component.filename != ".." {
            var item = Self.item(name: component.filename, path: RemotePath.join(path, component.filename),
                                 attributes: component.attributes)
            if item.isSymlink, let target = try? await sftp.getAttributes(at: item.path) {
                // Symlinks auf Verzeichnisse sollen sich wie Verzeichnisse öffnen lassen.
                item.isDirectory = Self.isDirectory(target)
                item.size = Int64(target.size ?? 0)
            }
            items.append(item)
        }
        return items
    }

    public func stat(_ path: String) async throws -> FileItem {
        let attributes = try await run(path) { try await self.sftp.getAttributes(at: path) }
        return Self.item(name: RemotePath.lastComponent(path), path: RemotePath.normalize(path), attributes: attributes)
    }

    public func createDirectory(_ path: String) async throws {
        try await run(path) { try await self.sftp.createDirectory(atPath: path) }
    }

    public func removeFile(_ path: String) async throws {
        try await run(path) { try await self.sftp.remove(at: path) }
    }

    public func removeDirectory(_ path: String) async throws {
        try await run(path) { try await self.sftp.rmdir(at: path) }
    }

    /// Lässt den Server die SHA-256-Summe berechnen. Geht nur, wenn das Konto Befehle ausführen darf;
    /// bei reinen SFTP-Konten schlägt der Aufruf fehl und es gibt keine Prüfsumme.
    public func serverChecksum(_ path: String) async throws -> FileChecksum? {
        guard let output = try? await client.executeCommand(FileChecksum.sha256Command(for: path), maxResponseSize: 4096) else { return nil }
        return FileChecksum.parseSHA256Output(String(buffer: output))
    }

    public func rename(from: String, to: String) async throws {
        try await run(from) { try await self.sftp.rename(at: from, to: to) }
    }

    public func setPermissions(_ path: String, mode: UInt16) async throws {
        var attributes = SFTPFileAttributes()
        attributes.permissions = UInt32(mode & 0o7777)
        try await run(path) { try await self.sftp.setAttributes(at: path, to: attributes) }
    }

    public func setModificationDate(_ path: String, date: Date) async throws {
        let attributes = SFTPFileAttributes(accessModificationTime: .init(accessTime: date, modificationTime: date))
        try await run(path) { try await self.sftp.setAttributes(at: path, to: attributes) }
    }

    // MARK: Übertragung

    public func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await run(remotePath) {
            let file = try await self.sftp.openFile(filePath: remotePath, flags: .read)
            do {
                try await self.pump(from: file, to: localURL, offset: offset, progress: progress)
                try? await file.close()
            } catch {
                try? await file.close()
                throw error
            }
        }
    }

    private func pump(from file: SFTPFile, to localURL: URL, offset: Int64, progress: @escaping ProgressHandler) async throws {
        let fm = FileManager.default
        if offset == 0 || !fm.fileExists(atPath: localURL.path) {
            guard fm.createFile(atPath: localURL.path, contents: nil) else {
                throw DodoError.localFile(L("„\(localURL.path)“ kann nicht angelegt werden.", "Cannot create “\(localURL.path)”."))
            }
        }
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }
        // Alles hinter dem Fortsetzungspunkt verwerfen, dann dort weiterschreiben.
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(offset))

        var position = offset
        let chunk = Self.chunkSize
        while true {
            try Task.checkCancellation()
            let start = position
            let buffers = try await withThrowingTaskGroup(of: (Int, ByteBuffer).self) { group in
                for index in 0..<Self.window {
                    let chunkOffset = UInt64(start) + UInt64(index * chunk)
                    group.addTask { (index, try await Self.readFully(file, offset: chunkOffset, length: chunk)) }
                }
                var parts = [ByteBuffer?](repeating: nil, count: Self.window)
                for try await (index, buffer) in group { parts[index] = buffer }
                return parts.compactMap { $0 }
            }
            var reachedEnd = false
            for buffer in buffers {
                // In Reihenfolge schreiben; nach dem ersten kurzen Block ist die Datei zu Ende.
                if buffer.readableBytes > 0 {
                    try handle.write(contentsOf: Data(buffer.readableBytesView))
                    position += Int64(buffer.readableBytes)
                }
                if buffer.readableBytes < chunk { reachedEnd = true; break }
            }
            await progress(position)
            if reachedEnd { break }
        }
    }

    /// Liest genau `length` Bytes ab `offset` – weniger nur am Dateiende. Server dürfen kürzer antworten als angefragt.
    private static func readFully(_ file: SFTPFile, offset: UInt64, length: Int) async throws -> ByteBuffer {
        var result = ByteBuffer()
        while result.readableBytes < length {
            var part = try await file.read(from: offset + UInt64(result.readableBytes), length: UInt32(length - result.readableBytes))
            if part.readableBytes == 0 { break }
            result.writeBuffer(&part)
        }
        return result
    }

    public func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: localURL) } catch {
            throw DodoError.localFile(error.localizedDescription)
        }
        defer { try? handle.close() }
        try await run(remotePath) {
            var flags: SFTPOpenFileFlags = [.write, .create]
            if offset == 0 { flags.insert(.truncate) }
            let file = try await self.sftp.openFile(filePath: remotePath, flags: flags)
            do {
                try handle.seek(toOffset: UInt64(offset))
                var position = offset
                let chunk = Self.chunkSize
                while true {
                    try Task.checkCancellation()
                    guard let data = try handle.read(upToCount: chunk * Self.window), !data.isEmpty else { break }
                    let start = position
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        var index = 0
                        while index < data.count {
                            let slice = data.subdata(in: (data.startIndex + index)..<(data.startIndex + min(index + chunk, data.count)))
                            let writeOffset = UInt64(start) + UInt64(index)
                            group.addTask { try await file.write(ByteBuffer(bytes: slice), at: writeOffset) }
                            index += chunk
                        }
                        try await group.waitForAll()
                    }
                    // Erst melden, wenn das ganze Fenster bestätigt ist: Nur dann ist der Bereich lückenlos.
                    position += Int64(data.count)
                    await progress(position)
                }
                try await file.close()
            } catch {
                try? await file.close()
                throw error
            }
        }
    }

    // MARK: Hilfen

    private static func isDirectory(_ attributes: SFTPFileAttributes) -> Bool {
        guard let mode = attributes.permissions else { return false }
        return mode & 0o170000 == 0o040000
    }

    private static func item(name: String, path: String, attributes: SFTPFileAttributes) -> FileItem {
        let mode = attributes.permissions
        return FileItem(name: name, path: path,
                        isDirectory: isDirectory(attributes),
                        isSymlink: mode.map { $0 & 0o170000 == 0o120000 } ?? false,
                        size: Int64(attributes.size ?? 0),
                        modified: attributes.accessModificationTime?.modificationTime,
                        permissions: mode.map { UInt16($0 & 0o7777) })
    }

    private func run<T>(_ path: String, _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch { throw Self.mapError(error, path: path) }
    }

    private static func mapStatus(_ status: SFTPMessage.Status, path: String?) -> DodoError {
        switch status.errorCode {
        case .noSuchFile: return .notFound(path ?? "")
        case .permissionDenied: return .permissionDenied(path ?? "")
        case .noConnection, .connectionLost: return .connectionLost
        case .unsupportedOperation: return .unsupported(L("Diese Aktion", "This action"))
        default:
            let detail = status.message.isEmpty ? "" : " (\(status.message))"
            return .generic(L("Der Server hat die Aktion für „\(path ?? "")“ abgelehnt\(detail).",
                              "The server refused the action for “\(path ?? "")”\(detail)."))
        }
    }

    /// Übersetzt Bibliotheksfehler in verständliche `DodoError`-Fälle.
    static func mapError(_ error: Error, path: String? = nil, host: String? = nil) -> Error {
        if error is DodoError { return error }
        if error is CancellationError { return DodoError.cancelled }
        if error is AuthenticationFailed { return DodoError.authenticationFailed }
        if let ssh = error as? SSHClientError {
            switch ssh {
            case .allAuthenticationOptionsFailed, .unsupportedPasswordAuthentication, .unsupportedPrivateKeyAuthentication,
                 .unsupportedHostBasedAuthentication:
                return DodoError.authenticationFailed
            case .channelCreationFailed:
                return DodoError.connectionLost
            }
        }
        // Citadel wirft den Status je nach Aufruf direkt oder verpackt in `SFTPError.errorStatus`.
        if let status = error as? SFTPMessage.Status { return mapStatus(status, path: path) }
        if let sftp = error as? SFTPError {
            switch sftp {
            case .errorStatus(let status):
                return mapStatus(status, path: path)
            case .connectionClosed, .noResponseTarget, .missingResponse, .fileHandleInvalid:
                return DodoError.connectionLost
            default:
                return DodoError.generic(L("Unerwartete Antwort des Servers.", "Unexpected response from the server."))
            }
        }
        if error is ChannelError || error is IOError { return host.map { DodoError.hostUnreachable($0) } ?? DodoError.connectionLost }
        let text = String(describing: error)
        if String(reflecting: type(of: error)).contains("NIOConnectionError") || text.contains("connectTimeout") {
            return DodoError.hostUnreachable(host ?? "")
        }
        if host != nil, text.contains("InvalidHostKey") { return DodoError.hostKeyRejected }
        if host != nil { return DodoError.generic(L("Verbindung fehlgeschlagen: \(text)", "Connection failed: \(text)")) }
        return DodoError.generic(text)
    }
}
