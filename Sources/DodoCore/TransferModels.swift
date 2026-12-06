import Foundation
import GRDB

public enum TransferDirection: String, Codable, Sendable { case upload, download }

public enum TransferState: String, Codable, Sendable {
    case pending, running, paused, completed, failed, cancelled

    public var isFinished: Bool { self == .completed || self == .cancelled }
    public var isActive: Bool { self == .pending || self == .running }

    public var displayName: String {
        switch self {
        case .pending: L("Wartet", "Waiting")
        case .running: L("Läuft", "Running")
        case .paused: L("Pausiert", "Paused")
        case .completed: L("Fertig", "Done")
        case .failed: L("Fehlgeschlagen", "Failed")
        case .cancelled: L("Abgebrochen", "Cancelled")
        }
    }
}

public enum TransferPriority: Int, Codable, Sendable, CaseIterable {
    case low = -1, normal = 0, high = 1
    public var displayName: String {
        switch self {
        case .low: L("Niedrig", "Low")
        case .normal: L("Normal", "Normal")
        case .high: L("Hoch", "High")
        }
    }
}

/// Ein Transfer in der Warteschlange. Wird nach jeder relevanten Änderung in die Datenbank geschrieben,
/// damit er einen App-Neustart überlebt und fortgesetzt werden kann.
public struct TransferRecord: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "transfer"

    public var id: UUID
    public var bookmarkID: UUID
    public var direction: TransferDirection
    public var localPath: String
    public var remotePath: String
    public var totalBytes: Int64
    /// Sicher übertragene Bytes. Rückt nur vor, wenn alle Bytes davor lückenlos angekommen sind.
    public var transferredBytes: Int64
    public var state: TransferState
    public var priority: TransferPriority
    public var errorMessage: String?
    public var createdAt: Date
    public var finishedAt: Date?
    /// Größe und Änderungsdatum der Quelle beim Start. Fortgesetzt wird nur, wenn beides noch stimmt –
    /// sonst würde der neue Rest an den alten Anfang gehängt.
    public var sourceSize: Int64?
    public var sourceModified: Date?

    public init(id: UUID = UUID(), bookmarkID: UUID, direction: TransferDirection, localPath: String, remotePath: String,
                totalBytes: Int64 = 0, transferredBytes: Int64 = 0, state: TransferState = .pending,
                priority: TransferPriority = .normal, errorMessage: String? = nil, createdAt: Date = Date(),
                finishedAt: Date? = nil, sourceSize: Int64? = nil, sourceModified: Date? = nil) {
        self.id = id; self.bookmarkID = bookmarkID; self.direction = direction; self.localPath = localPath
        self.remotePath = remotePath; self.totalBytes = totalBytes; self.transferredBytes = transferredBytes
        self.state = state; self.priority = priority; self.errorMessage = errorMessage
        self.createdAt = createdAt; self.finishedAt = finishedAt
        self.sourceSize = sourceSize; self.sourceModified = sourceModified
    }

    /// Name, unter dem ein Upload auf dem Server liegt, bis er vollständig und geprüft ist.
    /// Fest aus der Kennung abgeleitet, damit ein fortgesetzter Upload seine Teil-Datei wiederfindet.
    public var remotePartPath: String {
        let name = String(RemotePath.lastComponent(remotePath).prefix(180))
        return RemotePath.join(RemotePath.parent(remotePath), "\(name).\(id.uuidString.prefix(8).lowercased()).dodopart")
    }

    public var fileName: String {
        direction == .upload ? (localPath as NSString).lastPathComponent : RemotePath.lastComponent(remotePath)
    }

    public var fraction: Double {
        if state == .completed { return 1 }
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(transferredBytes) / Double(totalBytes))
    }
}

/// Einstellungen der App; als ein JSON-Dokument in der Datenbank abgelegt.
public struct AppSettings: Codable, Equatable, Sendable {
    public enum Editor: String, Codable, CaseIterable, Sendable, Identifiable {
        case systemDefault, vsCode
        public var id: String { rawValue }
        public var displayName: String {
            self == .vsCode ? "Visual Studio Code" : L("Standardprogramm", "Default app")
        }
    }

    public var showHiddenFiles = false
    public var singlePaneMode = false
    public var defaultConcurrentTransfers = 2
    public var editor: Editor = .systemDefault
    /// Fenster in Screenshots und Bildschirmfreigaben ausblenden.
    public var hideFromScreenCapture = false
    /// Dialoge mit Zugangsdaten (Bookmark-Editor, Passwortabfrage) werden immer ausgeblendet, wenn aktiv.
    public var protectCredentialDialogs = true
    public var confirmDeletes = true
    public var telemetryConsent = false

    public init() {}
}
