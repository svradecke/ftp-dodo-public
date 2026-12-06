import Foundation
import DodoCore
import DodoConnect

/// Die Verbindung, wie die MCP-Schnittstelle sie benutzt. Einziger Unterschied: Der Server rechnet keine Prüfsumme
/// für Namen mit Zeichen, die in einer Befehlszeile etwas bedeuten könnten. Der Pfad ist zwar für POSIX-Shells
/// geschützt, andere (Windows, fish) lesen ihn anders – und die Namen kann hier eine KI wählen.
final class McpFileSystem: RemoteFileSystem, @unchecked Sendable {
    let base: RemoteFileSystem
    init(_ base: RemoteFileSystem) { self.base = base }

    static func safeForShell(_ path: String) -> Bool {
        // U+2018–U+201B gelten PowerShell als Hochkomma.
        !path.unicodeScalars.contains {
            "\\\"'&|<>^%!$`;()\u{2018}\u{2019}\u{201A}\u{201B}".unicodeScalars.contains($0) || $0.value < 0x20
        }
    }

    var isEncrypted: Bool { base.isEncrypted }
    var preservesModificationDates: Bool { base.preservesModificationDates }
    var uploadsAtomically: Bool { base.uploadsAtomically }
    func serverChecksum(_ path: String) async throws -> FileChecksum? {
        Self.safeForShell(path) ? try await base.serverChecksum(path) : nil
    }
    func homeDirectory() async throws -> String { try await base.homeDirectory() }
    func list(_ path: String) async throws -> [FileItem] { try await base.list(path) }
    func stat(_ path: String) async throws -> FileItem { try await base.stat(path) }
    func createDirectory(_ path: String) async throws { try await base.createDirectory(path) }
    func removeFile(_ path: String) async throws { try await base.removeFile(path) }
    func removeDirectory(_ path: String) async throws { try await base.removeDirectory(path) }
    func rename(from: String, to: String) async throws { try await base.rename(from: from, to: to) }
    func setPermissions(_ path: String, mode: UInt16) async throws { try await base.setPermissions(path, mode: mode) }
    func setModificationDate(_ path: String, date: Date) async throws { try await base.setModificationDate(path, date: date) }
    func download(remotePath: String, to localURL: URL, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await base.download(remotePath: remotePath, to: localURL, resumeFrom: offset, progress: progress)
    }
    func upload(localURL: URL, to remotePath: String, resumeFrom offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await base.upload(localURL: localURL, to: remotePath, resumeFrom: offset, progress: progress)
    }
    func disconnect() async { await base.disconnect() }
}

/// Merkt sich, dass abgebrochen wurde, und führt den Abbruch aus.
final class Cancellable: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    private var cancelled = false

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func set(_ action: @escaping @Sendable () -> Void) {
        let now = lock.withLock { self.action = action; return cancelled }
        if now { action() }
    }

    func cancel() {
        let run: (@Sendable () -> Void)? = lock.withLock {
            guard !cancelled else { return nil }
            cancelled = true
            return action
        }
        run?()
    }
}
