import Foundation

public struct LogEntry: Identifiable, Sendable {
    public enum Level: String, Sendable { case info, success, warning, error }
    public let id = UUID()
    public let date: Date
    public let level: Level
    public let message: String
}

/// Protokoll aller Verbindungs- und Dateiaktionen. Thread-sicher; die UI abonniert `onChange`.
public final class ActivityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LogEntry] = []
    private let limit: Int
    /// Wird nach jeder Änderung aufgerufen (auf beliebigem Thread).
    public var onChange: (@Sendable () -> Void)?

    public init(limit: Int = 2000) { self.limit = limit }

    public var entries: [LogEntry] { lock.withLock { storage } }

    public func log(_ message: String, level: LogEntry.Level = .info, date: Date = Date()) {
        lock.withLock {
            storage.append(LogEntry(date: date, level: level, message: message))
            if storage.count > limit { storage.removeFirst(storage.count - limit) }
        }
        onChange?()
    }

    public func clear() {
        lock.withLock { storage.removeAll() }
        onChange?()
    }

    /// Text für den Export: eine Zeile pro Eintrag mit ISO-Zeitstempel.
    public func exportText() -> String {
        let formatter = ISO8601DateFormatter()
        return entries.map { "\(formatter.string(from: $0.date))  [\($0.level.rawValue.uppercased())]  \($0.message)" }
            .joined(separator: "\n") + "\n"
    }
}
