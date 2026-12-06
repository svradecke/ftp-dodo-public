import Foundation
import DodoCore
import DodoConnect

/// Persistenz der Warteschlange. `DodoDatabase` erfüllt das Protokoll; Tests nutzen eine einfache In-Memory-Variante.
public protocol TransferStore: Sendable {
    func saveTransfer(_ record: TransferRecord) throws
    func deleteTransfer(id: UUID) throws
    func allTransfers() throws -> [TransferRecord]
}

extension DodoDatabase: TransferStore {}

/// Momentaufnahme eines Transfers für die Anzeige.
public struct TransferSnapshot: Identifiable, Sendable, Equatable {
    public var record: TransferRecord
    public var bytesPerSecond: Double
    public var id: UUID { record.id }

    public var remainingSeconds: TimeInterval? {
        guard record.state == .running, bytesPerSecond > 1, record.totalBytes > 0 else { return nil }
        return Double(record.totalBytes - record.transferredBytes) / bytesPerSecond
    }
}

/// Liefert die Verbindung für ein Bookmark – verbindet bei Bedarf neu (z. B. nach einem App-Neustart).
public typealias ConnectionProvider = @Sendable (UUID) async throws -> RemoteFileSystem

/// Die Warteschlange. Ein Actor, damit Zustand und Planung ohne Sperren konsistent bleiben.
///
/// Damit kein Bit verloren geht:
/// - Download: Daten landen in `<Ziel>.dodopart`. Die Größe dieser Datei ist der Fortsetzungspunkt;
///   erst nach vollständigem, geprüftem Download wird sie an den Zielort verschoben.
/// - Upload: Daten landen unter einem vorläufigen Namen (`TransferRecord.remotePartPath`); das Ziel wird erst
///   ersetzt, wenn die Kopie vollständig und geprüft ist. Fortgesetzt wird ab
///   `min(Größe auf dem Server, gesichert bestätigte Bytes)` – so entstehen auch bei parallel gesendeten
///   Blöcken keine Lücken.
/// - Fortgesetzt wird nur, wenn Größe und Änderungsdatum der Quelle noch dieselben sind wie beim Start.
/// - Nach jeder Übertragung: Größenvergleich, Kontrolle, ob sich die Quelle währenddessen geändert hat,
///   und je nach `TransferVerification` eine Prüfsumme.
public actor TransferEngine {
    public static let partSuffix = ".dodopart"

    private var records: [UUID: TransferRecord] = [:]
    private var order: [UUID] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var speeds: [UUID: SpeedMeter] = [:]
    private var limits: [UUID: Int] = [:]
    private var verification: [UUID: TransferVerification] = [:]
    private var protected: Set<UUID> = []
    private var defaultLimit: Int
    private var lastPersist: [UUID: Date] = [:]
    private var lastEmit = Date.distantPast
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    private let store: TransferStore?
    private let provider: ConnectionProvider
    private let log: ActivityLog?
    private let continuation: AsyncStream<[TransferSnapshot]>.Continuation

    /// Strom von Momentaufnahmen der gesamten Warteschlange (für die UI).
    public nonisolated let updates: AsyncStream<[TransferSnapshot]>

    public init(store: TransferStore?, defaultLimit: Int = 2, log: ActivityLog? = nil, provider: @escaping ConnectionProvider) {
        self.store = store
        self.provider = provider
        self.log = log
        self.defaultLimit = max(1, defaultLimit)
        (updates, continuation) = AsyncStream.makeStream(of: [TransferSnapshot].self, bufferingPolicy: .bufferingNewest(1))
    }

    // MARK: Öffentliche Steuerung

    /// Lädt die gespeicherte Warteschlange. Was beim Beenden lief oder wartete, steht danach auf „Pausiert“
    /// und kann fortgesetzt werden.
    public func restore() {
        guard let saved = try? store?.allTransfers() else { return }
        for var record in saved where records[record.id] == nil {
            if record.state.isActive {
                record.state = .paused
                // Der gespeicherte Fortschritt hinkt bis zu einer Sekunde nach; die Teil-Datei kennt den wahren Stand.
                if record.direction == .download,
                   let size = (try? FileManager.default.attributesOfItem(atPath: record.localPath + Self.partSuffix))?[.size] as? NSNumber {
                    record.transferredBytes = size.int64Value
                }
                try? store?.saveTransfer(record)
            }
            records[record.id] = record
            order.append(record.id)
        }
        emit(force: true)
    }

    public func setLimit(_ limit: Int, for bookmarkID: UUID) {
        limits[bookmarkID] = max(1, limit)
        pump()
    }

    /// Wie gründlich Übertragungen dieses Servers geprüft werden (Voreinstellung: Prüfsumme, wenn der Server sie liefert).
    public func setVerification(_ mode: TransferVerification, for bookmarkID: UUID) {
        verification[bookmarkID] = mode
    }

    /// Diese Aufträge ersetzen nie etwas: Liegt am Ziel am Ende doch eine Datei, schlagen sie fehl.
    public func protectExisting(_ ids: Set<UUID>) {
        protected.formUnion(ids)
    }

    public func setDefaultLimit(_ limit: Int) {
        defaultLimit = max(1, limit)
        pump()
    }

    public func enqueue(_ newRecords: [TransferRecord]) {
        for var record in newRecords {
            record.state = .pending
            records[record.id] = record
            order.append(record.id)
            persist(record.id, force: true)
        }
        pump()
        emit(force: true)
    }

    public func pause(_ id: UUID) {
        guard let record = records[id], record.state.isActive else { return }
        setState(id, .paused)
        tasks[id]?.cancel()
        pump()
    }

    public func resume(_ id: UUID) {
        guard let record = records[id], record.state == .paused || record.state == .failed else { return }
        records[id]?.errorMessage = nil
        setState(id, .pending)
        pump()
    }

    public func cancel(_ id: UUID) {
        guard let record = records[id], !record.state.isFinished else { return }
        setState(id, .cancelled)
        if let task = tasks[id] { task.cancel() } else { cleanUpPartFile(record) }
        // Bei laufendem Task räumt `finished` auf, sobald er wirklich beendet ist.
        pump()
    }

    public func pauseAll() { for id in order { pause(id) } }
    public func resumeAll() { for id in order { resume(id) } }

    public func setPriority(_ priority: TransferPriority, for id: UUID) {
        records[id]?.priority = priority
        persist(id, force: true)
        pump()
        emit(force: true)
    }

    /// Entfernt einen Transfer aus der Liste (bricht ihn vorher ab, falls er noch aktiv ist).
    public func remove(_ id: UUID) {
        cancel(id)
        guard tasks[id] == nil else { return } // wird nach Task-Ende über clearFinished entfernbar
        drop(id)
        emit(force: true)
    }

    public func clearFinished() {
        for id in order where records[id]?.state.isFinished == true && tasks[id] == nil { drop(id) }
        emit(force: true)
    }

    public func snapshot() -> [TransferSnapshot] {
        order.compactMap { id in
            records[id].map { TransferSnapshot(record: $0, bytesPerSecond: $0.state == .running ? speeds[id]?.rate ?? 0 : 0) }
        }
    }

    /// Wartet, bis nichts mehr läuft oder wartet (für Tests und Synchronisation).
    public func waitUntilIdle() async {
        if isIdle { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private var isIdle: Bool {
        tasks.isEmpty && !records.values.contains { $0.state.isActive }
    }

    // MARK: Planung

    /// Startet wartende Transfers, solange das Limit des jeweiligen Servers nicht erreicht ist.
    /// Reihenfolge: höhere Priorität zuerst, bei gleicher Priorität der ältere Auftrag.
    private func pump() {
        var running: [UUID: Int] = [:]
        // Auch gerade abbrechende Tasks belegen ihren Platz, bis sie wirklich beendet sind.
        for id in tasks.keys {
            if let bookmark = records[id]?.bookmarkID { running[bookmark, default: 0] += 1 }
        }
        let waiting = order.compactMap { records[$0] }
            .filter { $0.state == .pending && tasks[$0.id] == nil }
            .sorted { ($0.priority.rawValue, $1.createdAt) > ($1.priority.rawValue, $0.createdAt) }
        for record in waiting {
            let limit = limits[record.bookmarkID] ?? defaultLimit
            guard running[record.bookmarkID, default: 0] < limit else { continue }
            running[record.bookmarkID, default: 0] += 1
            start(record)
        }
        if isIdle {
            idleWaiters.forEach { $0.resume() }
            idleWaiters.removeAll()
        }
    }

    private func start(_ record: TransferRecord) {
        let id = record.id
        setState(id, .running)
        speeds[id] = SpeedMeter(bytes: record.transferredBytes)
        let provider = self.provider
        let mode = verification[record.bookmarkID] ?? .checksum
        let keep = protected.contains(id)
        tasks[id] = Task { [weak self] in
            do {
                let fs = try await provider(record.bookmarkID)
                try Task.checkCancellation()
                let check: String
                switch record.direction {
                case .download: check = try await Self.runDownload(record, fs: fs, mode: mode, keep: keep, engine: self)
                case .upload: check = try await Self.runUpload(record, fs: fs, mode: mode, keep: keep, engine: self)
                }
                await self?.finished(id, error: nil, check: check)
            } catch {
                await self?.finished(id, error: error, check: nil)
            }
        }
    }

    /// Zwei Zeitstempel gelten als gleich, wenn sie höchstens 10 ms auseinanderliegen
    /// (die Datenbank speichert Millisekunden, Dateisysteme genauer).
    static func sameDate(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) < 0.01
        default: false
        }
    }

    private static func localState(_ path: String) -> (size: Int64, modified: Date?)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) != .typeDirectory,
              let size = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
        return (size, attributes[.modificationDate] as? Date)
    }

    /// Vergleicht die lokale Datei mit der entfernten über eine Prüfsumme. Liefert, womit geprüft wurde.
    private static func verify(local: URL, remotePath: String, fs: RemoteFileSystem, mode: TransferVerification,
                               failurePath: String) async throws -> String {
        let sizeOnly = L("Größe geprüft", "size verified")
        guard mode != .off else { return sizeOnly }
        guard let remote = try await fs.checksum(remotePath, readBack: mode == .full) else {
            try Task.checkCancellation()
            return sizeOnly
        }
        let localHex = try FileChecksum.hash(of: local, algorithm: remote.algorithm)
        guard localHex == remote.hex else { throw DodoError.verificationFailed(failurePath) }
        return remote.readBack
            ? L("\(remote.algorithm.displayName) geprüft (zurückgelesen)", "\(remote.algorithm.displayName) verified (read back)")
            : L("\(remote.algorithm.displayName) geprüft", "\(remote.algorithm.displayName) verified")
    }

    private static func runDownload(_ record: TransferRecord, fs: RemoteFileSystem, mode: TransferVerification,
                                    keep: Bool, engine: TransferEngine?) async throws -> String {
        let fm = FileManager.default
        let destination = URL(fileURLWithPath: record.localPath)
        let part = URL(fileURLWithPath: record.localPath + partSuffix)
        let remote = try await fs.stat(record.remotePath)
        await engine?.setTotal(record.id, remote.size)

        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var offset: Int64 = 0
        if let partSize = localState(part.path)?.size {
            // Fortsetzen nur, wenn die Datei auf dem Server noch dieselbe ist wie beim Start –
            // sonst würde der neue Rest an den alten Anfang gehängt.
            let unchanged = record.sourceSize == remote.size && sameDate(record.sourceModified, remote.modified)
            if unchanged && partSize <= remote.size { offset = partSize } else { try? fm.removeItem(at: part) }
        }
        await engine?.setSource(record.id, size: remote.size, modified: remote.modified, transferred: offset)
        try await fs.download(remotePath: record.remotePath, to: part, resumeFrom: offset) { bytes in
            await engine?.progress(record.id, bytes)
        }
        try Task.checkCancellation()

        // Ab hier gilt: lieber ein Fehler als eine stille Beschädigung. Eine verworfene Teil-Datei
        // lässt „Erneut versuchen“ von vorn beginnen.
        do {
            let after = try await fs.stat(record.remotePath)
            guard after.size == remote.size, sameDate(after.modified, remote.modified) else {
                throw DodoError.sourceChanged(record.remotePath)
            }
            guard localState(part.path)?.size == remote.size else { throw DodoError.verificationFailed(record.localPath) }
            let check = try await verify(local: part, remotePath: record.remotePath, fs: fs, mode: mode, failurePath: record.localPath)
            try Task.checkCancellation()
            // Auf die Platte zwingen, bevor die Datei ihren endgültigen Namen bekommt.
            if let handle = try? FileHandle(forWritingTo: part) {
                try? handle.synchronize()
                try? handle.close()
            }
            if keep {
                // Prüfen und Umbenennen in einem Schritt: Vorhandenes bleibt.
                if renamex_np(part.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
                    // Manche Laufwerke (SMB, exFAT) kennen das nicht; `moveItem` ersetzt ebenfalls nichts.
                    if errno == ENOTSUP || errno == EINVAL, !fm.fileExists(atPath: destination.path) {
                        try fm.moveItem(at: part, to: destination)
                    } else {
                        let occupied = fm.fileExists(atPath: destination.path)
                        let reason = String(cString: strerror(errno))
                        try? fm.removeItem(at: part)
                        throw occupied ? DodoError.alreadyExists(record.localPath) : DodoError.localFile(reason)
                    }
                }
            } else {
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
                    // Ein Ordner am Ziel wird nie samt Inhalt durch eine Datei ersetzt.
                    guard !isDirectory.boolValue else { throw DodoError.alreadyExists(record.localPath) }
                }
                // rename(2) ersetzt in einem Schritt: Es gibt keinen Augenblick ohne Datei unter dem Namen.
                guard Darwin.rename(part.path, destination.path) == 0 else {
                    throw DodoError.localFile(String(cString: strerror(errno)))
                }
            }
            // Änderungsdatum übernehmen, damit die Synchronisation die Datei als gleich erkennt.
            if let modified = remote.modified {
                try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
            }
            return check
        } catch let error as DodoError where error.discardsCopy {
            try? fm.removeItem(at: part)
            throw error
        }
    }

    /// Frisch nachgesehen, ohne Zwischenspeicher: Liegt am Ziel etwas (auch in anderer Schreibweise)?
    private static func requireFree(_ path: String, fs: RemoteFileSystem) async throws {
        let name = RemotePath.lastComponent(path).lowercased()
        if try await fs.list(RemotePath.parent(path)).contains(where: { $0.name.lowercased() == name }) {
            throw DodoError.alreadyExists(path)
        }
    }

    private static func runUpload(_ record: TransferRecord, fs: RemoteFileSystem, mode: TransferVerification,
                                  keep: Bool, engine: TransferEngine?) async throws -> String {
        let source = URL(fileURLWithPath: record.localPath)
        guard let local = localState(source.path) else {
            throw DodoError.localFile(L("„\(record.localPath)“ ist nicht mehr vorhanden.", "“\(record.localPath)” no longer exists."))
        }
        await engine?.setTotal(record.id, local.size)
        // Was am Ziel schon liegt, kommt aus einer Auflistung des Zielordners, die sich alle Uploads in diesen
        // Ordner teilen – statt zwei Anfragen je Datei (Ziel vorhanden? Ordner vorhanden?) eine je Ordner.
        let parent = RemotePath.parent(record.remotePath)
        let listing = await engine?.directoryListing(record.bookmarkID, parent, fs: fs)
        let existing: FileItem?
        if let listing {
            existing = listing.items?[RemotePath.lastComponent(record.remotePath)]
        } else {
            existing = try? await fs.stat(record.remotePath)
        }
        if existing?.isDirectory == true { throw DodoError.alreadyExists(record.remotePath) }
        // Unter vorläufigem Namen hochladen, damit das Ziel bis zum Schluss unberührt bleibt. Ausnahmen: Server,
        // bei denen ein Upload ohnehin erst vollständig sichtbar wird, und Ziele, die ein symbolischer Link sind
        // (der Link soll erhalten bleiben, nicht ersetzt werden).
        let direct = fs.uploadsAtomically || existing?.isSymlink == true
        let target = direct ? record.remotePath : record.remotePartPath

        var offset: Int64 = 0
        let unchanged = record.sourceSize == local.size && sameDate(record.sourceModified, local.modified)
        if record.transferredBytes > 0, unchanged, let partial = try? await fs.stat(target), !partial.isDirectory {
            offset = min(partial.size, record.transferredBytes, local.size)
        }
        await engine?.setSource(record.id, size: local.size, modified: local.modified, transferred: offset)
        if listing?.items == nil {
            try await fs.createDirectories(parent)
            await engine?.directoryCreated(record.bookmarkID, parent)
        }
        if keep, direct { try await requireFree(record.remotePath, fs: fs) }
        try await fs.upload(localURL: source, to: target, resumeFrom: offset) { bytes in
            await engine?.progress(record.id, bytes)
        }
        try Task.checkCancellation()

        do {
            guard let now = localState(source.path), now.size == local.size, sameDate(now.modified, local.modified) else {
                throw DodoError.sourceChanged(record.localPath)
            }
            guard try await fs.stat(target).size == local.size else { throw DodoError.verificationFailed(record.remotePath) }
            let check = try await verify(local: source, remotePath: target, fs: fs, mode: mode, failurePath: record.remotePath)
            try Task.checkCancellation()
            if !direct, keep {
                do {
                    try await requireFree(record.remotePath, fs: fs)
                    try await fs.rename(from: target, to: record.remotePath)
                } catch {
                    try? await fs.removeFile(target)
                    throw error
                }
            } else if !direct {
                // Die Berechtigungen der ersetzten Datei bleiben erhalten.
                if let permissions = existing?.permissions, existing?.isDirectory == false {
                    try? await fs.setPermissions(target, mode: permissions)
                }
                // Benennt dieser Server nicht auf einen vorhandenen Namen um (schon einmal festgestellt), gleich den
                // Umweg über den Sicherungsnamen nehmen, statt den Fehlversuch bei jeder Datei zu wiederholen.
                let known = await engine?.renameNeedsRemoval(record.bookmarkID) == true
                let swap = existing != nil && known
                if try await fs.replaceFile(record.remotePath, with: target, needsSwap: swap), !swap {
                    await engine?.noteRenameNeedsRemoval(record.bookmarkID)
                }
            }
            if let modified = local.modified {
                try? await fs.setModificationDate(record.remotePath, date: modified)
            }
            await engine?.uploaded(record, size: local.size, modified: local.modified, permissions: existing?.permissions)
            return check
        } catch let error as DodoError where error.discardsCopy {
            if !direct { try? await fs.removeFile(target) }
            throw error
        }
    }

    // MARK: Zwischenspeicher für Zielordner

    /// Inhalt eines Zielordners; `items == nil` heißt: Den Ordner gibt es (noch) nicht.
    struct DirectoryListing: Sendable {
        var items: [String: FileItem]?
        var loaded = Date()
    }

    private struct DirectoryKey: Hashable {
        let bookmarkID: UUID
        let path: String
    }

    private var directoryCache: [DirectoryKey: DirectoryListing] = [:]
    private var directoryLoads: [DirectoryKey: Task<DirectoryListing, Never>] = [:]
    private var removalBeforeRename: Set<UUID> = []
    /// Länger wird einer Auflistung nicht getraut – jemand anderes könnte den Ordner geändert haben.
    private static let directoryCacheLifetime: TimeInterval = 60

    /// Auflistung des Zielordners, höchstens einmal je Ordner geladen, auch wenn mehrere Uploads zugleich fragen.
    private func directoryListing(_ bookmarkID: UUID, _ path: String, fs: RemoteFileSystem) async -> DirectoryListing {
        let key = DirectoryKey(bookmarkID: bookmarkID, path: path)
        if let cached = directoryCache[key], Date().timeIntervalSince(cached.loaded) < Self.directoryCacheLifetime { return cached }
        if let running = directoryLoads[key] { return await running.value }
        let load = Task { () -> DirectoryListing in
            guard let items = try? await fs.list(path) else { return DirectoryListing(items: nil) }
            return DirectoryListing(items: Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }))
        }
        directoryLoads[key] = load
        let listing = await load.value
        directoryLoads[key] = nil
        directoryCache[key] = listing
        return listing
    }

    private func directoryCreated(_ bookmarkID: UUID, _ path: String) {
        let key = DirectoryKey(bookmarkID: bookmarkID, path: path)
        if directoryCache[key]?.items == nil { directoryCache[key] = DirectoryListing(items: [:]) }
    }

    /// Trägt die eben hochgeladene Datei in die Auflistung ein, damit ein weiterer Upload auf denselben Namen sie kennt.
    private func uploaded(_ record: TransferRecord, size: Int64, modified: Date?, permissions: UInt16?) {
        let key = DirectoryKey(bookmarkID: record.bookmarkID, path: RemotePath.parent(record.remotePath))
        let name = RemotePath.lastComponent(record.remotePath)
        directoryCache[key]?.items?[name] = FileItem(name: name, path: record.remotePath, isDirectory: false, size: size,
                                                     modified: modified, permissions: permissions)
    }

    private func renameNeedsRemoval(_ bookmarkID: UUID) -> Bool { removalBeforeRename.contains(bookmarkID) }
    private func noteRenameNeedsRemoval(_ bookmarkID: UUID) { removalBeforeRename.insert(bookmarkID) }

    /// Nach einem Fehler oder wenn nichts mehr läuft, wird dem Zwischenspeicher nicht mehr getraut.
    private func forgetDirectories(of bookmarkID: UUID? = nil) {
        if let bookmarkID {
            directoryCache = directoryCache.filter { $0.key.bookmarkID != bookmarkID }
        } else {
            directoryCache = [:]
        }
    }

    // MARK: Rückmeldungen aus den Tasks

    private func setTotal(_ id: UUID, _ total: Int64) {
        records[id]?.totalBytes = total
    }

    /// Merkt sich den Zustand der Quelle beim Start und den tatsächlichen Fortsetzungspunkt.
    private func setSource(_ id: UUID, size: Int64, modified: Date?, transferred: Int64) {
        records[id]?.sourceSize = size
        records[id]?.sourceModified = modified
        if records[id]?.state == .running { records[id]?.transferredBytes = transferred }
        speeds[id] = SpeedMeter(bytes: transferred)
        persist(id, force: true)
    }

    private func progress(_ id: UUID, _ bytes: Int64) {
        guard records[id]?.state == .running else { return }
        records[id]?.transferredBytes = bytes
        speeds[id]?.update(bytes: bytes)
        persist(id, force: false)
        emit(force: false)
    }

    private func finished(_ id: UUID, error: Error?, check: String?) {
        tasks[id] = nil
        speeds[id] = nil
        guard var record = records[id] else { pump(); return }
        switch record.state {
        case .cancelled:
            cleanUpPartFile(record)
        case .paused, .pending, .completed:
            break // pausiert oder inzwischen wieder eingereiht: Fortschritt bleibt erhalten
        case .failed, .running:
            if let error, !(error is CancellationError), (error as? DodoError) != .cancelled {
                record.state = .failed
                if (error as? DodoError)?.discardsCopy == true { record.transferredBytes = 0 }
                record.errorMessage = error.userMessage
                log?.log(L("Transfer fehlgeschlagen: \(record.fileName) – \(error.userMessage)",
                           "Transfer failed: \(record.fileName) – \(error.userMessage)"), level: .error)
            } else if error == nil {
                record.state = .completed
                record.transferredBytes = record.totalBytes
                record.finishedAt = Date()
                let verb = record.direction == .upload ? L("Hochgeladen", "Uploaded") : L("Heruntergeladen", "Downloaded")
                let detail = [Format.bytes(record.totalBytes), check].compactMap { $0 }.joined(separator: ", ")
                log?.log("\(verb): \(record.direction == .upload ? record.remotePath : record.localPath) (\(detail))",
                         level: .success)
            } else {
                record.state = .paused
            }
            records[id] = record
        }
        if error != nil { forgetDirectories(of: record.bookmarkID) }
        persist(id, force: true)
        pump()
        if isIdle { forgetDirectories() }
        emit(force: true)
    }

    // MARK: Intern

    private func setState(_ id: UUID, _ state: TransferState) {
        records[id]?.state = state
        persist(id, force: true)
        emit(force: true)
    }

    /// Entfernt die Teil-Datei eines abgebrochenen Transfers – lokal bzw. auf dem Server.
    private func cleanUpPartFile(_ record: TransferRecord) {
        guard record.direction == .upload else {
            try? FileManager.default.removeItem(atPath: record.localPath + Self.partSuffix)
            return
        }
        // Nie gestartet: Auf dem Server liegt nichts, also auch keine Verbindung dafür aufbauen.
        guard record.sourceSize != nil else { return }
        let provider = self.provider
        Task {
            guard let fs = try? await provider(record.bookmarkID) else { return }
            try? await fs.removeFile(record.remotePartPath)
        }
    }

    private func drop(_ id: UUID) {
        records[id] = nil
        order.removeAll { $0 == id }
        lastPersist[id] = nil
        try? store?.deleteTransfer(id: id)
    }

    /// Fortschritt höchstens einmal pro Sekunde speichern – Zustandswechsel immer sofort.
    private func persist(_ id: UUID, force: Bool) {
        guard let store, let record = records[id] else { return }
        let now = Date()
        if !force, let last = lastPersist[id], now.timeIntervalSince(last) < 1 { return }
        lastPersist[id] = now
        try? store.saveTransfer(record)
    }

    private func emit(force: Bool) {
        let now = Date()
        if !force, now.timeIntervalSince(lastEmit) < 0.15 { return }
        lastEmit = now
        continuation.yield(snapshot())
    }
}

/// Geglättete Geschwindigkeit (exponentieller Mittelwert), damit Anzeige und Restzeit nicht springen.
struct SpeedMeter {
    private var lastBytes: Int64
    private var lastTime = Date()
    private(set) var rate: Double = 0

    init(bytes: Int64) { lastBytes = bytes }

    mutating func update(bytes: Int64, now: Date = Date()) {
        let elapsed = now.timeIntervalSince(lastTime)
        guard elapsed >= 0.3 else { return }
        let current = Double(bytes - lastBytes) / elapsed
        rate = rate == 0 ? current : rate * 0.7 + current * 0.3
        lastBytes = bytes
        lastTime = now
    }
}

extension DodoError {
    /// Fehler, nach denen die bisher übertragene Kopie unbrauchbar ist und verworfen wird.
    var discardsCopy: Bool {
        switch self {
        case .verificationFailed, .sourceChanged: true
        default: false
        }
    }
}
