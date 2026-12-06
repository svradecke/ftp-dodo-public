import Foundation
import DodoCore

/// Dateisystem im Arbeitsspeicher. Dient den Unit-Tests von Transfer-Engine und Synchronisation
/// und kann Abbrüche mitten in einer Übertragung simulieren.
public actor InMemoryFileSystem: RemoteFileSystem {
    public struct Node: Sendable {
        public var data: Data?
        public var modified: Date
        public var permissions: UInt16
        public var isDirectory: Bool { data == nil }
    }

    public private(set) var nodes: [String: Node] = ["/": Node(data: nil, modified: Date(), permissions: 0o755)]
    /// Bricht die nächste Übertragung nach so vielen Bytes mit `connectionLost` ab (einmalig).
    public var failAfterBytes: Int64?
    /// Künstliche Verzögerung pro Block, um Pausieren/Abbrechen testen zu können.
    public var chunkDelay: Duration = .zero
    public var chunkSize = 4096
    public nonisolated let isEncrypted = true
    /// Ob der „Server“ selbst eine Prüfsumme liefert.
    public var providesChecksum = true
    /// Verfälscht beim nächsten Upload bzw. Download ein Byte (einmalig) – simuliert einen Übertragungsfehler.
    public var corruptNextTransfer = false
    /// Meldet den nächsten Upload als fertig, obwohl so viele Bytes am Ende fehlen (einmalig).
    public var dropTailBytes = 0
    /// Wie oft `serverChecksum` aufgerufen wurde.
    public private(set) var checksumCalls = 0

    public func setProvidesChecksum(_ value: Bool) { providesChecksum = value }
    public func setCorruptNextTransfer(_ value: Bool) { corruptNextTransfer = value }
    public func setDropTailBytes(_ value: Int) { dropTailBytes = value }

    public func serverChecksum(_ path: String) async throws -> FileChecksum? {
        checksumCalls += 1
        guard providesChecksum, let data = try node(path).data else { return nil }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("dodo-mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp)
        return FileChecksum(algorithm: .sha256, hex: try FileChecksum.hash(of: temp, algorithm: .sha256))
    }

    public init() {}

    public func setFailAfterBytes(_ value: Int64?) { failAfterBytes = value }
    /// Fehler, mit dem `failAfterBytes` abbricht (Standard: Verbindung verloren; etwa „kein Platz“ zum Nachstellen).
    public var failure: DodoError = .connectionLost
    public func setFailure(_ value: DodoError) { failure = value }
    /// Lässt die nächste Umbenennung auf jedes dieser Ziele einmal scheitern (etwa ein Verbindungsabbruch mitten im Ersetzen).
    public var failRenamesTo: Set<String> = []
    public func setFailRenamesTo(_ value: Set<String>) { failRenamesTo = value }
    public func setChunkDelay(_ value: Duration) { chunkDelay = value }

    public func addFile(_ path: String, data: Data, modified: Date = Date()) {
        let p = RemotePath.normalize(path)
        var dir = RemotePath.parent(p)
        while nodes[dir] == nil {
            nodes[dir] = Node(data: nil, modified: modified, permissions: 0o755)
            dir = RemotePath.parent(dir)
        }
        nodes[p] = Node(data: data, modified: modified, permissions: 0o644)
    }

    public func data(at path: String) -> Data? { nodes[RemotePath.normalize(path)]?.data }

    private func node(_ path: String) throws -> Node {
        guard let node = nodes[RemotePath.normalize(path)] else { throw DodoError.notFound(path) }
        return node
    }

    private func item(_ path: String, _ node: Node) -> FileItem {
        FileItem(name: RemotePath.lastComponent(path), path: path, isDirectory: node.isDirectory,
                 size: Int64(node.data?.count ?? 0), modified: node.modified, permissions: node.permissions)
    }

    public func homeDirectory() async throws -> String { "/" }

    /// Zählt Anfragen, damit Tests prüfen können, dass nicht je Datei gefragt wird.
    public private(set) var listCalls = 0
    public private(set) var statCalls = 0

    public func list(_ path: String) async throws -> [FileItem] {
        listCalls += 1
        let dir = RemotePath.normalize(path)
        guard try node(dir).isDirectory else { throw DodoError.notFound(path) }
        return nodes.filter { $0.key != "/" && RemotePath.parent($0.key) == dir }
            .map { item($0.key, $0.value) }.sorted { $0.name < $1.name }
    }

    public func stat(_ path: String) async throws -> FileItem {
        statCalls += 1
        let p = RemotePath.normalize(path)
        return item(p, try node(p))
    }

    public func createDirectory(_ path: String) async throws {
        let p = RemotePath.normalize(path)
        guard nodes[p] == nil else { throw DodoError.alreadyExists(path) }
        guard nodes[RemotePath.parent(p)]?.isDirectory == true else { throw DodoError.notFound(RemotePath.parent(p)) }
        nodes[p] = Node(data: nil, modified: Date(), permissions: 0o755)
    }

    public func removeFile(_ path: String) async throws {
        let p = RemotePath.normalize(path)
        guard try !node(p).isDirectory else { throw DodoError.generic("is a directory") }
        nodes[p] = nil
    }

    public func removeDirectory(_ path: String) async throws {
        let p = RemotePath.normalize(path)
        guard try node(p).isDirectory else { throw DodoError.generic("not a directory") }
        guard !nodes.keys.contains(where: { $0 != "/" && RemotePath.parent($0) == p }) else {
            throw DodoError.generic("directory not empty")
        }
        nodes[p] = nil
    }

    public func rename(from: String, to: String) async throws {
        let source = RemotePath.normalize(from), target = RemotePath.normalize(to)
        _ = try node(source)
        guard nodes[target] == nil else { throw DodoError.alreadyExists(to) }
        if failRenamesTo.remove(target) != nil { throw DodoError.connectionLost }
        for (key, value) in nodes where key == source || key.hasPrefix(source + "/") {
            nodes[key] = nil
            nodes[target + key.dropFirst(source.count)] = value
        }
    }

    public func setPermissions(_ path: String, mode: UInt16) async throws {
        let p = RemotePath.normalize(path)
        _ = try node(p)
        nodes[p]?.permissions = mode
    }

    public func setModificationDate(_ path: String, date: Date) async throws {
        let p = RemotePath.normalize(path)
        _ = try node(p)
        nodes[p]?.modified = date
    }

    public func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        guard let data = try node(remotePath).data else { throw DodoError.notFound(remotePath) }
        if offset == 0 || !FileManager.default.fileExists(atPath: localURL.path) {
            FileManager.default.createFile(atPath: localURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(offset))
        var position = Int(offset)
        var sent: Int64 = 0
        while position < data.count {
            try Task.checkCancellation()
            if chunkDelay != .zero { try await Task.sleep(for: chunkDelay) }
            let end = min(position + chunkSize, data.count)
            var chunk = data.subdata(in: position..<end)
            if corruptNextTransfer, !chunk.isEmpty {
                corruptNextTransfer = false
                chunk[chunk.startIndex] ^= 0x01
            }
            try handle.write(contentsOf: chunk)
            sent += Int64(end - position)
            position = end
            await progress(Int64(position))
            if let limit = failAfterBytes, sent >= limit {
                failAfterBytes = nil
                throw failure
            }
        }
    }

    public func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        let source = try Data(contentsOf: localURL)
        let p = RemotePath.normalize(remotePath)
        guard nodes[RemotePath.parent(p)]?.isDirectory == true else { throw DodoError.notFound(RemotePath.parent(p)) }
        var existing = offset == 0 ? Data() : (nodes[p]?.data ?? Data())
        existing = existing.prefix(Int(offset))
        nodes[p] = Node(data: existing, modified: Date(), permissions: nodes[p]?.permissions ?? 0o644)
        var position = Int(offset)
        var sent: Int64 = 0
        while position < source.count {
            try Task.checkCancellation()
            if chunkDelay != .zero { try await Task.sleep(for: chunkDelay) }
            let end = min(position + chunkSize, source.count)
            var chunk = source.subdata(in: position..<end)
            if corruptNextTransfer, !chunk.isEmpty {
                corruptNextTransfer = false
                chunk[chunk.startIndex] ^= 0x01
            }
            nodes[p]?.data?.append(chunk)
            sent += Int64(end - position)
            position = end
            await progress(Int64(position))
            if let limit = failAfterBytes, sent >= limit {
                failAfterBytes = nil
                throw failure
            }
        }
        if dropTailBytes > 0, let count = nodes[p]?.data?.count, count >= dropTailBytes {
            nodes[p]?.data?.removeLast(dropTailBytes)
            dropTailBytes = 0
        }
    }

    public func disconnect() async {}
}
