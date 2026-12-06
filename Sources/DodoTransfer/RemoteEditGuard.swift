import Foundation
import DodoCore
import DodoConnect

/// Schutz beim Bearbeiten von Server-Dateien: Beim Öffnen wird der Stand der Datei auf dem Server gemerkt (Größe und
/// Änderungsdatum). Vor dem Zurückschreiben wird er verglichen. Hat jemand die Datei inzwischen geändert, wird nicht
/// still überschrieben, sondern gefragt.
public enum RemoteEditGuard {
    /// Stand einer Datei auf dem Server.
    public struct Snapshot: Sendable, Equatable {
        public var size: Int64
        public var modified: Date?
        public init(size: Int64, modified: Date?) { self.size = size; self.modified = modified }
    }

    public enum Verdict: Sendable, Equatable {
        /// Unverändert: Zurückschreiben ist sicher.
        case unchanged
        /// Der Server hat eine andere Fassung (Größe oder Datum weichen ab).
        case changed(Snapshot)
        /// Die Datei gibt es auf dem Server nicht mehr (gelöscht oder verschoben). Es geht nichts verloren, wenn
        /// sie neu angelegt wird; der Nutzer erfährt es trotzdem.
        case gone
        /// Der Stand ließ sich nicht abfragen (Verbindung, Rechte). Nicht still überschreiben.
        case unverifiable(String)
    }

    /// Zeitstempel gelten innerhalb dieser Toleranz als gleich (Server runden auf Sekunden).
    public static let tolerance: TimeInterval = 2

    public static func snapshot(of item: FileItem) -> Snapshot { Snapshot(size: item.size, modified: item.modified) }

    /// Der aktuelle Stand, `nil` wenn die Datei fehlt.
    public static func currentSnapshot(_ fs: RemoteFileSystem, path: String) async throws -> Snapshot? {
        do { return snapshot(of: try await fs.stat(path)) }
        catch DodoError.notFound { return nil }
    }

    public static func compare(baseline: Snapshot, current: Snapshot?) -> Verdict {
        guard let current else { return .gone }
        if current.size != baseline.size { return .changed(current) }
        if let a = baseline.modified, let b = current.modified, abs(a.timeIntervalSince(b)) > tolerance {
            return .changed(current)
        }
        return .unchanged
    }

    /// Fragt den Server und vergleicht mit dem gemerkten Stand.
    public static func check(_ fs: RemoteFileSystem, path: String, baseline: Snapshot) async -> Verdict {
        do { return compare(baseline: baseline, current: try await currentSnapshot(fs, path: path)) }
        catch { return .unverifiable(error.localizedDescription) }
    }
}
