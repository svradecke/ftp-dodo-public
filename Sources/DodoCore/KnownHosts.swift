import Foundation
import GRDB

/// Ein Server-Schlüssel, dem der Nutzer vertraut hat.
public struct KnownHost: Codable, Identifiable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "knownHost"
    public var host: String
    public var port: Int
    public var keyType: String
    /// SHA256-Fingerabdruck in der Form, die auch `ssh-keygen -lf` ausgibt.
    public var fingerprint: String
    public var addedAt: Date

    public var id: String { "\(host):\(port)" }

    public init(host: String, port: Int, keyType: String, fingerprint: String, addedAt: Date = Date()) {
        self.host = host; self.port = port; self.keyType = keyType; self.fingerprint = fingerprint; self.addedAt = addedAt
    }
}

public enum HostKeyVerdict: Equatable, Sendable {
    /// Schlüssel ist bekannt und stimmt überein.
    case trusted
    /// Für diesen Server ist noch kein Schlüssel gespeichert.
    case unknown
    /// Es ist ein anderer Schlüssel gespeichert – möglicher Man-in-the-Middle-Angriff.
    case changed(previousFingerprint: String)
}

public protocol KnownHostsStore: Sendable {
    func knownHost(host: String, port: Int) throws -> KnownHost?
    func trust(_ host: KnownHost) throws
    func forget(host: String, port: Int) throws
    func allKnownHosts() throws -> [KnownHost]
}

public extension KnownHostsStore {
    func verdict(host: String, port: Int, fingerprint: String) throws -> HostKeyVerdict {
        guard let known = try knownHost(host: host.lowercased(), port: port) else { return .unknown }
        return known.fingerprint == fingerprint ? .trusted : .changed(previousFingerprint: known.fingerprint)
    }
}
