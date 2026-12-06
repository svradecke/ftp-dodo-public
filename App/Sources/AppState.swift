import SwiftUI
import AppKit
import DodoCore
import DodoConnect
import DodoTransfer
import DodoSync

extension Notification.Name {
    /// Ein Transfer wurde fertig – Dateilisten sollen sich aktualisieren.
    static let dodoTransferFinished = Notification.Name("dodoTransferFinished")
}

/// Schlüsselbund plus nur für diese Sitzung eingegebene Passwörter (z. B. bei „Schnell verbinden“).
struct LayeredSecrets: SecretStore {
    let session: [String: String]
    let base: SecretStore
    func secret(for account: String) throws -> String? { try session[account] ?? base.secret(for: account) }
    func setSecret(_ secret: String?, for account: String) throws { try base.setSecret(secret, for: account) }
}

/// App-weiter Zustand: Datenbank, Schlüsselbund, Verbindungen, Warteschlange, Protokoll.
/// Fenster-spezifischer Zustand (Pfade, Auswahl) liegt in `SessionModel`.
@MainActor
final class AppState: ObservableObject {
    let db: DodoDatabase
    let keychain: SecretStore = KeychainStore()
    let log = ActivityLog()
    private(set) var engine: TransferEngine!

    @Published var bookmarks: [Bookmark] = []
    @Published var recents: [Bookmark] = []
    @Published var transfers: [TransferSnapshot] = []
    @Published var logEntries: [LogEntry] = []
    @Published var knownHosts: [KnownHost] = []
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            try? db.saveSettings(settings)
            let limit = settings.defaultConcurrentTransfers
            Task { await engine.setDefaultLimit(limit) }
        }
    }

    private var connections: [UUID: RemoteFileSystem] = [:]
    private var connecting: [UUID: Task<RemoteFileSystem, Error>] = [:]
    /// Nicht gespeicherte Verbindungen aus „Schnell verbinden“.
    private var adhocBookmarks: [UUID: Bookmark] = [:]
    private var sessionSecrets: [String: String] = [:]
    /// Überwachte Abgleiche und die Zahl der dabei gefundenen, noch nicht bestätigten Änderungen.
    @Published var syncProfiles: [SyncProfile] = []
    @Published var pendingSync: [UUID: Int] = [:]
    private var profileTimer: Timer?
    /// Bookmarks, bei denen das gespeicherte Geheimnis in diesem Verbindungsversuch schon an ssh gegeben wurde.
    private var offeredSecrets: Set<UUID> = []
    private var edits: [RemoteEdit] = []
    private var editTimer: Timer?
    private var completedCount = 0

    init() {
        // Fällt die Datei-Datenbank aus (z. B. kein Schreibrecht), läuft die App mit flüchtigen Daten weiter.
        var openError: Error?
        do { db = try DodoDatabase(url: DodoDatabase.defaultURL) } catch {
            openError = error
            db = try! DodoDatabase()
        }
        settings = db.loadSettings()
        engine = TransferEngine(store: db, defaultLimit: settings.defaultConcurrentTransfers, log: log) { [weak self] id in
            guard let self else { throw DodoError.notConnected }
            return try await self.connection(for: id)
        }
        log.onChange = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.logEntries = self.log.entries
            }
        }
        reload()
        Task {
            await engine.restore()
            for bookmark in bookmarks {
                await engine.setLimit(bookmark.maxConcurrentTransfers, for: bookmark.id)
                await engine.setVerification(bookmark.verification, for: bookmark.id)
            }
            for await snapshot in engine.updates {
                transfers = snapshot
                let completed = snapshot.filter { $0.record.state == .completed }.count
                if completed != completedCount {
                    completedCount = completed
                    NotificationCenter.default.post(name: .dodoTransferFinished, object: nil)
                }
            }
        }
        profileTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkSyncProfiles() }
        }
        log.log(L("ftp-dodo gestartet. Alle Daten bleiben lokal auf diesem Mac.", "ftp-dodo started. All data stays on this Mac."))
        if let openError {
            // Die Datei bleibt unangetastet; Änderungen dieser Sitzung gehen beim Beenden verloren.
            log.log(L("Die Datenbank \(DodoDatabase.defaultURL.path) ließ sich nicht öffnen (\(openError.localizedDescription)). ftp-dodo arbeitet bis zum Beenden mit einer leeren, nicht gespeicherten Datenbank; die Datei selbst bleibt unverändert.",
                      "The database \(DodoDatabase.defaultURL.path) could not be opened (\(openError.localizedDescription)). Until quitting, ftp-dodo works with an empty database that is not saved; the file itself stays unchanged."),
                    level: .error)
        }
    }

    func reload() {
        bookmarks = (try? db.bookmarks()) ?? []
        recents = ((try? db.recentBookmarks(limit: 8)) ?? []).map(\.bookmark)
        knownHosts = (try? db.allKnownHosts()) ?? []
        syncProfiles = (try? db.syncProfiles()) ?? []
    }

    var favorites: [Bookmark] { bookmarks.filter(\.isFavorite) }

    func bookmark(_ id: UUID) -> Bookmark? {
        bookmarks.first { $0.id == id } ?? adhocBookmarks[id]
    }

    // MARK: Bookmarks

    /// Speichert das Bookmark in der Datenbank und das Geheimnis (falls angegeben) im Schlüsselbund.
    func save(_ bookmark: Bookmark, secret: String?) throws {
        try db.save(bookmark)
        if let secret { try keychain.setSecret(secret, for: bookmark.keychainAccount) }
        adhocBookmarks[bookmark.id] = nil
        Task {
            await engine.setLimit(bookmark.maxConcurrentTransfers, for: bookmark.id)
            await engine.setVerification(bookmark.verification, for: bookmark.id)
        }
        reload()
    }

    func delete(_ bookmark: Bookmark) {
        try? db.deleteBookmark(id: bookmark.id)
        try? keychain.setSecret(nil, for: bookmark.keychainAccount)
        disconnect(bookmark.id)
        reload()
    }

    func toggleFavorite(_ bookmark: Bookmark) {
        var copy = bookmark
        copy.isFavorite.toggle()
        try? db.save(copy)
        reload()
    }

    func registerAdhoc(_ bookmark: Bookmark) { adhocBookmarks[bookmark.id] = bookmark }

    func forget(_ host: KnownHost) {
        try? db.forget(host: host.host, port: host.port)
        reload()
    }

    // MARK: Verbindungen

    /// Liefert die Verbindung zu einem Bookmark und baut sie bei Bedarf (neu) auf.
    /// Browser und Transfer-Engine teilen sich eine Verbindung pro Server; SFTP multiplext die Anfragen.
    func connection(for bookmarkID: UUID) async throws -> RemoteFileSystem {
        if let existing = connections[bookmarkID] {
            let alive = (existing as? SFTPFileSystem)?.isConnected ?? (existing as? SystemSSHFileSystem)?.isConnected ?? true
            if alive { return existing }
            connections[bookmarkID] = nil
            log.log(L("Verbindung war unterbrochen – verbinde neu.", "Connection was interrupted – reconnecting."), level: .warning)
        }
        if let pending = connecting[bookmarkID] { return try await pending.value }
        guard let bookmark = bookmark(bookmarkID) else { throw DodoError.notConnected }
        let task = Task { try await self.open(bookmark) }
        connecting[bookmarkID] = task
        defer { connecting[bookmarkID] = nil }
        let fs = try await task.value
        connections[bookmarkID] = fs
        return fs
    }

    private func open(_ bookmark: Bookmark) async throws -> RemoteFileSystem {
        let account = bookmark.keychainAccount
        // Ein Passwort braucht: SFTP mit Passwort-Anmeldung, S3 immer, FTP und WebDAV nur mit Benutzername (sonst anonym).
        let needsPassword = bookmark.kind == .sftp ? bookmark.authMethod == .password
                                                   : bookmark.kind.isObjectStorage || !bookmark.username.isEmpty
        if needsPassword, sessionSecrets[account] == nil,
           ((try? keychain.secret(for: account)) ?? nil) == nil {
            guard let password = Prompt.text(title: L("Passwort für \(bookmark.subtitle)", "Password for \(bookmark.subtitle)"),
                                             message: L("Das Passwort wird nur für diese Sitzung verwendet. Zum dauerhaften Speichern im Schlüsselbund das Bookmark bearbeiten.",
                                                        "The password is used for this session only. Edit the bookmark to store it in the keychain."),
                                             secure: true, confirm: L("Verbinden", "Connect")) else { throw DodoError.cancelled }
            sessionSecrets[account] = password
        }
        log.log(L("Verbinde mit \(bookmark.subtitle) über \(bookmark.kind.displayName) …",
                  "Connecting to \(bookmark.subtitle) via \(bookmark.kind.displayName) …"))
        let policy = HostKeyPolicy(store: db) { [weak self] challenge in
            await self?.askAboutHostKey(challenge) ?? false
        }
        do {
            offeredSecrets.remove(bookmark.id)
            let fs = try await ConnectionFactory.connect(bookmark: bookmark,
                                                         secrets: LayeredSecrets(session: sessionSecrets, base: keychain),
                                                         hostKeyPolicy: policy,
                                                         sshPrompt: { [weak self] request in
                                                             await self?.answerSSHPrompt(request, bookmark: bookmark)
                                                         })
            if fs.isEncrypted {
                log.log(L("Verbunden mit \(bookmark.host) (verschlüsselt).", "Connected to \(bookmark.host) (encrypted)."), level: .success)
            } else {
                log.log(L("Verbunden mit \(bookmark.host) – UNVERSCHLÜSSELT. Passwort und Dateien gehen im Klartext über das Netz.",
                          "Connected to \(bookmark.host) – NOT ENCRYPTED. Password and files travel in clear text."), level: .warning)
            }
            if adhocBookmarks[bookmark.id] == nil { try? db.recordConnection(bookmarkID: bookmark.id) }
            reload()
            return fs
        } catch {
            if (error as? DodoError) == .authenticationFailed { sessionSecrets[account] = nil }
            log.log(L("Verbindung zu \(bookmark.host) fehlgeschlagen: \(error.userMessage)",
                      "Connection to \(bookmark.host) failed: \(error.userMessage)"), level: .error)
            throw error
        }
    }

    func disconnect(_ bookmarkID: UUID) {
        guard let fs = connections.removeValue(forKey: bookmarkID) else { return }
        Task { await fs.disconnect() }
        if let bookmark = bookmark(bookmarkID) {
            log.log(L("Verbindung zu \(bookmark.host) getrennt.", "Disconnected from \(bookmark.host)."))
        }
    }

    /// Beantwortet Rückfragen des System-ssh (Passwort, Passphrase, Einmalcode, unbekannter Server).
    private func answerSSHPrompt(_ request: SSHPromptRequest, bookmark: Bookmark) -> String? {
        switch request.kind {
        case .info:
            log.log(request.text)
            return ""
        case .confirm:
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Rückfrage von SSH", "Question from SSH")
            // Der Text stammt wörtlich von ssh (englisch). Bei einem unbekannten Server steht darin der Fingerabdruck.
            alert.informativeText = L("ssh fragt vor dem Verbinden mit \(bookmark.host):\n\n", "ssh asks before connecting to \(bookmark.host):\n\n") + request.text
                + L("\n\nBestätige nur, wenn du dem Server vertraust. Er wird dann in ~/.ssh/known_hosts gemerkt.",
                    "\n\nOnly confirm if you trust the server. It is then remembered in ~/.ssh/known_hosts.")
            alert.addButton(withTitle: L("Abbrechen", "Cancel"))
            alert.addButton(withTitle: L("Ja, fortfahren", "Yes, continue"))
            return alert.runModal() == .alertSecondButtonReturn ? "yes" : nil
        case .secret:
            // Ein gespeichertes Passwort bzw. eine Passphrase einmal anbieten; fragt ssh erneut, war es falsch
            // oder es geht um etwas anderes (z. B. einen Einmalcode) – dann den Nutzer fragen.
            let lower = request.text.lowercased()
            if !offeredSecrets.contains(bookmark.id), lower.contains("password") || lower.contains("passphrase"),
               let stored = (try? keychain.secret(for: bookmark.keychainAccount)) ?? nil, !stored.isEmpty {
                offeredSecrets.insert(bookmark.id)
                return stored
            }
            return Prompt.text(title: L("SSH-Anmeldung bei \(bookmark.host)", "SSH sign-in to \(bookmark.host)"),
                               message: request.text, secure: true, confirm: L("Weiter", "Continue"))
        }
    }

    // MARK: Überwachte Abgleiche

    func profile(bookmarkID: UUID, local: String, remote: String) -> SyncProfile? {
        syncProfiles.first { $0.bookmarkID == bookmarkID && $0.localPath == local && $0.remotePath == remote }
    }

    func save(_ profile: SyncProfile) {
        try? db.save(profile)
        reload()
    }

    func delete(_ profile: SyncProfile) {
        try? db.deleteSyncProfile(id: profile.id)
        pendingSync[profile.id] = nil
        reload()
    }

    /// Prüft fällige Abgleiche – nur für Server, zu denen gerade eine Verbindung besteht, damit im Hintergrund
    /// nie ein Passwort- oder Schlüsseldialog aufgeht. Es wird nur verglichen, nie übertragen oder gelöscht.
    func checkSyncProfiles(force: Bool = false) async {
        for var profile in syncProfiles {
            guard let fs = connections[profile.bookmarkID] else { continue }
            let due = profile.lastChecked.map { Date().timeIntervalSince($0) >= Double(profile.intervalMinutes * 60) } ?? true
            guard force || due else { continue }
            let options = SyncOptions(mode: SyncMode(rawValue: profile.mode) ?? .upload, deleteOrphans: profile.deleteOrphans,
                                      includeHidden: bookmark(profile.bookmarkID)?.hiddenFilePolicy != .skip)
            guard let actions = try? await SyncRunner.preview(fs: fs, localRoot: URL(fileURLWithPath: profile.localPath),
                                                              remoteRoot: profile.remotePath, options: options) else { continue }
            profile.lastChecked = Date()
            try? db.save(profile)
            let previous = pendingSync[profile.id] ?? 0
            pendingSync[profile.id] = actions.isEmpty ? nil : actions.count
            if !actions.isEmpty, actions.count != previous {
                log.log(L("Überwachter Abgleich: \(actions.count) Änderung(en) zwischen \(profile.localPath) und \(profile.remotePath). Vorschau im Fenster öffnen, um sie zu übernehmen.",
                          "Watched sync: \(actions.count) change(s) between \(profile.localPath) and \(profile.remotePath). Open the preview in the window to apply them."),
                        level: .warning)
            }
        }
        syncProfiles = (try? db.syncProfiles()) ?? syncProfiles
    }

    /// Warnung bei unbekanntem oder geändertem Server-Schlüssel. Standard-Schaltfläche ist immer „Abbrechen“.
    private func askAboutHostKey(_ challenge: HostKeyChallenge) -> Bool {
        let alert = NSAlert()
        let details = L("Server: \(challenge.host):\(challenge.port)\nSchlüsseltyp: \(challenge.keyType)\nFingerabdruck: \(challenge.fingerprint)",
                        "Server: \(challenge.host):\(challenge.port)\nKey type: \(challenge.keyType)\nFingerprint: \(challenge.fingerprint)")
        var trustTitle = L("Vertrauen und verbinden", "Trust and connect")
        if case .changed(let previous) = challenge.verdict {
            alert.alertStyle = .critical
            alert.messageText = L("Warnung: Der Server-Schlüssel hat sich geändert!", "Warning: the server key has changed!")
            alert.informativeText = L("Der Server meldet sich mit einem anderen Schlüssel als beim letzten Mal. Das passiert nach einer Neuinstallation des Servers – oder wenn jemand die Verbindung abfängt. Verbinde dich nur, wenn du den Grund kennst.\n\n\(details)\nBisher: \(previous)",
                                      "The server presents a different key than last time. This happens after a server reinstall – or when someone intercepts the connection. Only connect if you know the reason.\n\n\(details)\nPrevious: \(previous)")
            trustTitle = L("Neuen Schlüssel trotzdem akzeptieren", "Accept the new key anyway")
            log.log(L("Server-Schlüssel von \(challenge.host) hat sich geändert.", "Server key of \(challenge.host) has changed."), level: .warning)
        } else {
            alert.alertStyle = .warning
            alert.messageText = L("Unbekannter Server", "Unknown server")
            alert.informativeText = L("Mit diesem Server warst du noch nie verbunden. Vergleiche den Fingerabdruck mit der Angabe deines Hosters oder Administrators, bevor du ihm vertraust.\n\n\(details)",
                                      "You have never connected to this server. Compare the fingerprint with the one from your hoster or administrator before trusting it.\n\n\(details)")
        }
        alert.addButton(withTitle: L("Abbrechen", "Cancel"))
        alert.addButton(withTitle: trustTitle)
        let trusted = alert.runModal() == .alertSecondButtonReturn
        if trusted { DispatchQueue.main.async { self.reload() } }
        return trusted
    }

    // MARK: Remote bearbeiten

    struct RemoteEdit {
        let localURL: URL
        let remotePath: String
        let bookmarkID: UUID
        var lastModified: Date
        /// Stand der Datei auf dem Server beim Öffnen bzw. nach dem letzten eigenen Hochladen.
        var baseline: RemoteEditGuard.Snapshot?
        /// Läuft gerade eine Prüfung oder Rückfrage zu dieser Bearbeitung?
        var checking = false
    }

    /// Beobachtet eine heruntergeladene Datei und lädt sie nach jedem Speichern wieder hoch.
    /// Abfrage per Zeitstempel statt Dateideskriptor, weil Editoren wie VS Code atomar speichern (neue Datei, dann umbenennen).
    func watchEdit(localURL: URL, remotePath: String, bookmarkID: UUID, baseline: RemoteEditGuard.Snapshot?) {
        let modified = (try? localURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        edits.removeAll { $0.localURL == localURL }
        edits.append(RemoteEdit(localURL: localURL, remotePath: remotePath, bookmarkID: bookmarkID, lastModified: modified, baseline: baseline))
        guard editTimer == nil else { return }
        editTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkEdits() }
        }
    }

    private func checkEdits() {
        for index in edits.indices {
            let edit = edits[index]
            guard !edit.checking,
                  let modified = try? edit.localURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified > edit.lastModified else { continue }
            edits[index].lastModified = modified
            edits[index].checking = true
            Task { await self.writeBack(edit.localURL) }
        }
    }

    private func editIndex(_ url: URL) -> Int? { edits.firstIndex { $0.localURL == url } }

    /// Lädt eine gespeicherte Bearbeitung hoch – aber nur, wenn die Datei auf dem Server seit dem Öffnen
    /// unverändert ist. Sonst Rückfrage; Abbrechen lässt den Server unangetastet (die Datei auf dem Mac bleibt).
    private func writeBack(_ localURL: URL) async {
        guard let index = editIndex(localURL) else { return }
        let edit = edits[index]
        defer { if let i = editIndex(localURL) { edits[i].checking = false } }

        if let baseline = edit.baseline {
            let verdict: RemoteEditGuard.Verdict
            do { verdict = await RemoteEditGuard.check(try await connection(for: edit.bookmarkID), path: edit.remotePath, baseline: baseline) }
            catch { verdict = .unverifiable(error.userMessage) }
            switch verdict {
            case .unchanged: break
            case .gone:
                log.log(L("\(edit.remotePath) gibt es auf dem Server nicht mehr – wird neu angelegt.",
                          "\(edit.remotePath) no longer exists on the server – it will be created again."), level: .warning)
            case .changed, .unverifiable:
                guard confirmOverwriteOfEdit(edit, verdict: verdict) else {
                    log.log(L("Nicht hochgeladen: \(edit.remotePath) wurde auf dem Server geändert. Deine Fassung liegt unter \(edit.localURL.path). Speichern im Editor fragt erneut.",
                              "Not uploaded: \(edit.remotePath) was changed on the server. Your version is at \(edit.localURL.path). Saving in the editor asks again."),
                            level: .warning)
                    return
                }
            }
        }
        log.log(L("Änderung erkannt – lade \(edit.remotePath) hoch.", "Change detected – uploading \(edit.remotePath)."))
        let record = TransferRecord(bookmarkID: edit.bookmarkID, direction: .upload, localPath: edit.localURL.path,
                                    remotePath: edit.remotePath, priority: .high)
        await engine.enqueue([record])
        await rebaseline(localURL, after: record.id)
    }

    /// Nach dem eigenen Hochladen den neuen Stand des Servers merken, sonst sähe der nächste Speichervorgang
    /// wie eine fremde Änderung aus.
    private func rebaseline(_ localURL: URL, after id: UUID) async {
        for _ in 0..<1200 {
            if let state = await engine.snapshot().first(where: { $0.id == id })?.record.state {
                if state == .completed {
                    guard let edit = editIndex(localURL).map({ edits[$0] }),
                          let fs = try? await connection(for: edit.bookmarkID),
                          let now = try? await RemoteEditGuard.currentSnapshot(fs, path: edit.remotePath),
                          let i = editIndex(localURL) else { return }
                    edits[i].baseline = now
                    return
                }
                if state == .failed || state == .cancelled { return }
            } else { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func confirmOverwriteOfEdit(_ edit: RemoteEdit, verdict: RemoteEditGuard.Verdict) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        let name = (edit.remotePath as NSString).lastPathComponent
        switch verdict {
        case .unverifiable(let reason):
            alert.messageText = L("„\(name)“ konnte auf dem Server nicht geprüft werden", "“\(name)” could not be checked on the server")
            alert.informativeText = L("Ob die Datei dort inzwischen geändert wurde, ließ sich nicht feststellen (\(reason)). Wenn du sie jetzt hochlädst, könnten Änderungen anderer verloren gehen.",
                                      "It could not be determined whether the file was changed there meanwhile (\(reason)). Uploading now could discard someone else's changes.")
        default:
            alert.messageText = L("„\(name)“ wurde auf dem Server geändert", "“\(name)” was changed on the server")
            alert.informativeText = L("Seit du die Datei geöffnet hast, hat jemand anderes sie auf dem Server geändert. Wenn du jetzt hochlädst, wird diese Fassung überschrieben und ist weg.\n\nMit „Nicht hochladen“ bleibt der Server unangetastet; deine Fassung bleibt auf deinem Mac in\n\(edit.localURL.path)",
                                      "Someone else changed the file on the server since you opened it. Uploading now overwrites that version for good.\n\n“Don't upload” leaves the server untouched; your version stays on your Mac at\n\(edit.localURL.path)")
        }
        alert.addButton(withTitle: L("Nicht hochladen", "Don't upload"))
        let overwrite = alert.addButton(withTitle: L("Trotzdem überschreiben", "Overwrite anyway"))
        overwrite.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: Protokoll

    func exportLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ftp-dodo-protokoll.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? log.exportText().write(to: url, atomically: true, encoding: .utf8)
    }
}
