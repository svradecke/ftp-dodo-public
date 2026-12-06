import Foundation
import GRDB

public enum ProtocolKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case sftp, ftps, ftp, webdav, s3, b2, googleDrive, oneDrive, dropbox, nextcloud
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sftp: "SFTP (SSH)"
        case .ftps: "FTPS (FTP über TLS)"
        case .ftp: "FTP"
        case .webdav: "WebDAV"
        case .s3: "Amazon S3"
        case .b2: "Backblaze B2"
        case .googleDrive: "Google Drive"
        case .oneDrive: "OneDrive"
        case .dropbox: "Dropbox"
        case .nextcloud: "Nextcloud"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .sftp: 22
        case .ftp, .ftps: 21
        default: 443
        }
    }

    /// Nur unverschlüsseltes FTP überträgt Zugangsdaten und Inhalte im Klartext.
    public var isEncrypted: Bool { self != .ftp }

    /// Welche Protokolle die Verbindungsschicht heute tatsächlich bedient.
    /// Google Drive, OneDrive und Dropbox brauchen eine bei den Anbietern registrierte App (OAuth) und fehlen noch.
    public var isImplemented: Bool {
        switch self {
        case .sftp, .ftp, .ftps, .webdav, .nextcloud, .s3, .b2: true
        case .googleDrive, .oneDrive, .dropbox: false
        }
    }

    /// Protokolle über HTTP(S), bei denen TLS abschaltbar ist (z. B. für Geräte im lokalen Netz).
    public var isHTTPBased: Bool { self == .webdav || self == .nextcloud || self == .s3 || self == .b2 }
    public var isObjectStorage: Bool { self == .s3 || self == .b2 }
    public var usesTLS: Bool { self == .ftps || isHTTPBased }
}

public enum AuthMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case password, privateKey
    /// Anmeldung über das OpenSSH des Systems: SSH-Agent, 2FA, Sicherheitsschlüssel, RSA, `~/.ssh/config`.
    case systemSSH
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .password: L("Passwort", "Password")
        case .privateKey: L("SSH-Schlüssel (Ed25519)", "SSH key (Ed25519)")
        case .systemSSH: L("System-SSH (Agent, 2FA, RSA, ~/.ssh/config)", "System SSH (agent, 2FA, RSA, ~/.ssh/config)")
        }
    }
}

/// Wie gründlich eine Übertragung nach dem letzten Byte kontrolliert wird. Die Größe wird immer verglichen.
public enum TransferVerification: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Nur Größenvergleich.
    case off
    /// Zusätzlich Prüfsumme, wenn der Server sie ohne erneute Übertragung liefert.
    case checksum
    /// Prüfsumme immer; liefert der Server keine, wird die Datei zur Kontrolle noch einmal gelesen.
    case full

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .off: L("Nur Größe vergleichen", "Compare size only")
        case .checksum: L("Prüfsumme, wenn der Server sie liefert", "Checksum if the server provides it")
        case .full: L("Immer Prüfsumme (liest notfalls zurück)", "Always checksum (reads back if needed)")
        }
    }
}

/// Was beim Übertragen von Ordnern mit Dateien geschieht, deren Name mit einem Punkt beginnt. Einzeln ausgewählte
/// Dateien sind davon nicht betroffen, und `.DS_Store` wird in Ordnern nie mit übertragen.
public enum HiddenFilePolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Nachfragen, wenn ein Ordner versteckte Einträge enthält, die gerade nicht angezeigt werden.
    case ask
    case include
    case skip

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .ask: L("Nachfragen", "Ask")
        case .include: L("Mitkopieren", "Copy them")
        case .skip: L("Auslassen", "Leave them out")
        }
    }
}

/// Was geschieht, wenn eine Datei am Ziel schon vorhanden ist.
public enum ExistingFilePolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Vor dem Übertragen nachfragen (identische Dateien werden ohne Rückfrage übersprungen).
    case ask
    /// Ohne Rückfrage ersetzen.
    case replace
    /// Vorhandene Dateien nie anfassen.
    case skip
    /// Nur ersetzen, wenn die Quelle neuer ist.
    case newer

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .ask: L("Nachfragen", "Ask")
        case .replace: L("Immer ersetzen", "Always replace")
        case .skip: L("Immer überspringen", "Always skip")
        case .newer: L("Nur ersetzen, wenn die Quelle neuer ist", "Replace only if the source is newer")
        }
    }
}

/// Ein gespeicherter Server. Enthält bewusst **kein** Passwort – das liegt im Schlüsselbund.
public struct Bookmark: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "bookmark"

    public var id: UUID
    public var name: String
    public var kind: ProtocolKind
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: AuthMethod
    public var privateKeyPath: String
    public var remoteStartPath: String
    public var localStartPath: String
    public var colorHex: String
    public var symbol: String
    public var notes: String
    public var isFavorite: Bool
    public var maxConcurrentTransfers: Int
    public var createdAt: Date
    /// Region für S3-Signaturen, z. B. "eu-central-1".
    public var region: String
    /// HTTP-basierte Protokolle ohne TLS verwenden (nur für vertrauenswürdige lokale Netze).
    public var plainHTTP: Bool
    /// TLS-Zertifikat nicht prüfen (selbst signierte Zertifikate, z. B. auf einem NAS).
    public var allowInvalidCertificate: Bool
    /// Beim Öffnen des Terminals den SSH-Agent weiterreichen (`ssh -A`).
    public var agentForwarding: Bool
    /// Kontrolle nach jeder Übertragung.
    public var verification: TransferVerification
    /// Umgang mit Dateien, die am Ziel schon vorhanden sind.
    public var existingFilePolicy: ExistingFilePolicy
    /// Umgang mit versteckten Dateien in Ordnern, die übertragen werden.
    public var hiddenFilePolicy: HiddenFilePolicy

    public init(id: UUID = UUID(), name: String = "", kind: ProtocolKind = .sftp, host: String = "", port: Int = 22,
                username: String = "", authMethod: AuthMethod = .password, privateKeyPath: String = "",
                remoteStartPath: String = "", localStartPath: String = "", colorHex: String = "#3B82F6",
                symbol: String = "server.rack", notes: String = "", isFavorite: Bool = false,
                maxConcurrentTransfers: Int = 4, createdAt: Date = Date(), region: String = "", plainHTTP: Bool = false,
                allowInvalidCertificate: Bool = false, agentForwarding: Bool = false,
                verification: TransferVerification = .checksum, existingFilePolicy: ExistingFilePolicy = .ask,
                hiddenFilePolicy: HiddenFilePolicy = .ask) {
        self.id = id; self.name = name; self.kind = kind; self.host = host; self.port = port
        self.username = username; self.authMethod = authMethod; self.privateKeyPath = privateKeyPath
        self.remoteStartPath = remoteStartPath; self.localStartPath = localStartPath
        self.colorHex = colorHex; self.symbol = symbol; self.notes = notes; self.isFavorite = isFavorite
        self.maxConcurrentTransfers = maxConcurrentTransfers; self.createdAt = createdAt
        self.region = region; self.plainHTTP = plainHTTP
        self.allowInvalidCertificate = allowInvalidCertificate; self.agentForwarding = agentForwarding
        self.verification = verification; self.existingFilePolicy = existingFilePolicy
        self.hiddenFilePolicy = hiddenFilePolicy
    }

    /// Ob diese Verbindung Daten und Zugangsdaten verschlüsselt überträgt.
    public var isEncrypted: Bool {
        if kind == .ftp { return false }
        if kind.isHTTPBased { return !plainHTTP }
        return true
    }

    public var displayName: String { name.isEmpty ? host : name }
    public var subtitle: String { "\(username.isEmpty ? "" : username + "@")\(host)\(port == kind.defaultPort ? "" : ":\(port)")" }

    /// Schlüssel für das Passwort bzw. die Schlüssel-Passphrase im Schlüsselbund.
    public var keychainAccount: String { id.uuidString }

    public var isValid: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(port) }
}

/// Ein gespeicherter Abgleich, der regelmäßig geprüft wird. Geändert wird erst nach Bestätigung in der Vorschau.
public struct SyncProfile: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncProfile"
    public var id: UUID
    public var bookmarkID: UUID
    public var localPath: String
    public var remotePath: String
    /// Rohwert von `SyncMode` (das Modul DodoSync liegt über DodoCore).
    public var mode: String
    public var deleteOrphans: Bool
    public var intervalMinutes: Int
    public var lastChecked: Date?

    public init(id: UUID = UUID(), bookmarkID: UUID, localPath: String, remotePath: String, mode: String,
                deleteOrphans: Bool = false, intervalMinutes: Int = 15, lastChecked: Date? = nil) {
        self.id = id; self.bookmarkID = bookmarkID; self.localPath = localPath; self.remotePath = remotePath
        self.mode = mode; self.deleteOrphans = deleteOrphans; self.intervalMinutes = intervalMinutes; self.lastChecked = lastChecked
    }
}

public struct HistoryEntry: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "history"
    public var id: UUID
    public var bookmarkID: UUID
    public var date: Date
    public init(id: UUID = UUID(), bookmarkID: UUID, date: Date = Date()) {
        self.id = id; self.bookmarkID = bookmarkID; self.date = date
    }
}

/// Ein Eintrag in einer Dateiliste – lokal wie remote.
public struct FileItem: Identifiable, Hashable, Sendable {
    public var name: String
    public var path: String
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var size: Int64
    public var modified: Date?
    public var permissions: UInt16?

    public var id: String { path }

    public init(name: String, path: String, isDirectory: Bool, isSymlink: Bool = false, size: Int64 = 0,
                modified: Date? = nil, permissions: UInt16? = nil) {
        self.name = name; self.path = path; self.isDirectory = isDirectory; self.isSymlink = isSymlink
        self.size = size; self.modified = modified; self.permissions = permissions
    }

    public var isHidden: Bool { name.hasPrefix(".") }
}

/// Unix-Berechtigungen als Text ("rwxr-xr-x") und Oktalzahl ("755").
public enum Permissions {
    public static func symbolic(_ mode: UInt16) -> String {
        let chars: [Character] = ["r", "w", "x"]
        var out = ""
        for shift in stride(from: 8, through: 0, by: -1) {
            out.append(mode & (1 << UInt16(shift)) != 0 ? chars[(8 - shift) % 3] : "-")
        }
        return out
    }

    public static func octal(_ mode: UInt16) -> String {
        String(mode & 0o7777, radix: 8).leftPadded(to: 3)
    }

    /// Akzeptiert "755", "0644"; `nil` bei ungültiger Eingabe.
    public static func parseOctal(_ text: String) -> UInt16? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(t.count), t.allSatisfy({ ("0"..."7").contains($0) }) else { return nil }
        return UInt16(t, radix: 8)
    }
}

extension String {
    func leftPadded(to length: Int, with pad: Character = "0") -> String {
        count >= length ? self : String(repeating: pad, count: length - count) + self
    }
}

public enum Format {
    public static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    public static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "–" }
        return bytes(Int64(bytesPerSecond)) + "/s"
    }

    public static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "–" }
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min \(s % 60) s" }
        return "\(s / 3600) h \((s % 3600) / 60) min"
    }
}
