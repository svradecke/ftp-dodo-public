import SwiftUI
import AppKit
import DodoCore
import DodoConnect
import DodoTransfer
import NetFS

enum PaneSide { case local, remote }

/// Zustand eines Fensters bzw. Tabs: eine Verbindung, lokaler und entfernter Ordner, Auswahl.
@MainActor
final class SessionModel: ObservableObject {
    enum Status: Equatable {
        case disconnected, connecting, connected, failed(String)
    }
    enum BottomTab: String { case queue, log }

    let id = UUID()
    let app: AppState

    @Published var bookmark: Bookmark?
    @Published var status: Status = .disconnected
    @Published var remotePath = "/"
    @Published var remoteItems: [FileItem] = []
    @Published var remoteSelection: Set<String> = []
    @Published var remoteLoading = false
    @Published var remoteFilter = ""
    @Published var localURL: URL
    @Published var localItems: [FileItem] = []
    @Published var localSelection: Set<String> = []
    @Published var localFilter = ""
    @Published var activeSide: PaneSide = .local
    @Published var previewURL: URL?
    @Published var showSync = false
    @Published var showQuickConnect = false
    @Published var editingBookmark: Bookmark?
    @Published var permissionsTarget: FileItem?
    @Published var focusMode = false
    @Published var bottomTab: BottomTab = .queue
    @Published var showBottomPanel = true
    /// Offene Rückfrage zu Dateien, die am Ziel schon vorhanden sind.
    @Published var conflictPrompt: ConflictPrompt?
    /// Was die App gerade vorbereitet (z. B. „Prüfe, welche Dateien schon vorhanden sind …“); `nil` = nichts.
    @Published var activity: String?
    private var activityTask: Task<Void, Never>?
    private var activityToken: UUID?
    @Published var errorMessage: String?
    @Published var focusFilterToken = 0
    @Published var showSearch = false
    @Published var zipListing: ZipListing?
    /// Vorgabe für den Abgleich-Dialog, wenn er aus einem überwachten Abgleich heraus geöffnet wird.
    var syncPreset: SyncProfile?
    private var selectAfterLoad: String?
    private var localLoadGeneration = 0
    private var pendingLocalSelection: Set<String>?

    struct ZipListing: Identifiable {
        let id = UUID()
        let name: String
        let text: String
    }

    private(set) var fs: RemoteFileSystem?
    private var observer: NSObjectProtocol?

    init(app: AppState) {
        self.app = app
        localURL = FileManager.default.homeDirectoryForCurrentUser
        loadLocal()
        observer = NotificationCenter.default.addObserver(forName: .dodoTransferFinished, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.loadLocal()
                await self?.loadRemote()
            }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    var isConnected: Bool { status == .connected }
    var selectedLocal: [FileItem] { localItems.filter { localSelection.contains($0.id) } }
    var selectedRemote: [FileItem] { remoteItems.filter { remoteSelection.contains($0.id) } }
    var visibleLocal: [FileItem] { localItems.filter { Glob.matches($0.name, pattern: localFilter) } }
    var visibleRemote: [FileItem] { remoteItems.filter { Glob.matches($0.name, pattern: remoteFilter) } }

    /// Führt eine Aktion aus und zeigt Fehler verständlich an, statt sie zu verschlucken.
    func perform(_ body: @escaping () async throws -> Void) {
        Task {
            do { try await body() } catch {
                if (error as? DodoError) == .cancelled { return }
                app.log.log(error.userMessage, level: .error)
                errorMessage = error.userMessage
            }
        }
    }

    // MARK: Verbindung

    func connect(_ bookmark: Bookmark) {
        if let current = self.bookmark, current.id != bookmark.id { disconnect() }
        self.bookmark = bookmark
        status = .connecting
        remoteItems = []
        Task {
            do {
                let fs = try await app.connection(for: bookmark.id)
                self.fs = fs
                status = .connected
                let start = bookmark.remoteStartPath.isEmpty ? try await fs.homeDirectory() : bookmark.remoteStartPath
                remotePath = start
                if !bookmark.localStartPath.isEmpty {
                    navigateLocal(URL(fileURLWithPath: (bookmark.localStartPath as NSString).expandingTildeInPath))
                }
                await loadRemote()
            } catch {
                self.fs = nil
                status = (error as? DodoError) == .cancelled ? .disconnected : .failed(error.userMessage)
            }
        }
    }

    func disconnect() {
        if let bookmark { app.disconnect(bookmark.id) }
        fs = nil
        bookmark = nil
        status = .disconnected
        remoteItems = []
        remoteSelection = []
    }

    /// Verbindung für Aktionen; verbindet nach einem Abbruch transparent neu.
    private func remote() async throws -> RemoteFileSystem {
        guard let bookmark else { throw DodoError.notConnected }
        let fs = try await app.connection(for: bookmark.id)
        self.fs = fs
        return fs
    }

    // MARK: Navigation

    func loadRemote() async {
        guard bookmark != nil, status == .connected else { return }
        remoteLoading = true
        defer { remoteLoading = false }
        do {
            let items = try await remote().list(remotePath)
            remoteItems = items.filter { app.settings.showHiddenFiles || !$0.isHidden }
            remoteSelection = remoteSelection.intersection(Set(remoteItems.map(\.id)))
        } catch {
            app.log.log(error.userMessage, level: .error)
            errorMessage = error.userMessage
        }
    }

    func navigateRemote(_ path: String) {
        let previous = remotePath
        remotePath = RemotePath.normalize(path)
        remoteFilter = ""
        Task {
            guard bookmark != nil else { return }
            remoteLoading = true
            defer { remoteLoading = false }
            do {
                let items = try await remote().list(remotePath)
                remoteItems = items.filter { app.settings.showHiddenFiles || !$0.isHidden }
                remoteSelection = selectAfterLoad.map { [$0] } ?? []
                selectAfterLoad = nil
            } catch {
                remotePath = previous
                app.log.log(error.userMessage, level: .error)
                errorMessage = error.userMessage
            }
        }
    }

    /// Liest den lokalen Ordner im Hintergrund. Das Auflisten kann warten müssen – etwa auf die Datenschutz-Abfrage
    /// von macOS oder ein träges Netzlaufwerk – und darf dabei nie das Fenster einfrieren.
    func loadLocal() {
        let url = localURL, showHidden = app.settings.showHiddenFiles
        localLoadGeneration += 1
        let generation = localLoadGeneration
        Task.detached(priority: .userInitiated) {
            let items = (try? LocalFileSystem.list(url, showHidden: showHidden)) ?? []
            await MainActor.run {
                guard generation == self.localLoadGeneration else { return } // inzwischen wurde woanders hin gewechselt
                self.localItems = items
                self.localSelection = self.pendingLocalSelection ?? self.localSelection.intersection(Set(items.map(\.id)))
                self.pendingLocalSelection = nil
            }
        }
    }

    func navigateLocal(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
        localURL = url.standardizedFileURL
        localFilter = ""
        localSelection = []
        loadLocal()
    }

    func open(_ item: FileItem, side: PaneSide) {
        switch side {
        case .local:
            if item.isDirectory { navigateLocal(URL(fileURLWithPath: item.path)) }
            else { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
        case .remote:
            if item.isDirectory { navigateRemote(item.path) } else { editRemote(item) }
        }
    }

    func goUp(_ side: PaneSide) {
        switch side {
        case .local: navigateLocal(localURL.deletingLastPathComponent())
        case .remote: navigateRemote(RemotePath.parent(remotePath))
        }
    }

    func refresh() {
        loadLocal()
        Task { await loadRemote() }
    }

    // MARK: Übertragung

    func upload(_ urls: [URL], to directory: String? = nil) {
        guard let bookmark, !urls.isEmpty else { return }
        let target = directory ?? remotePath
        performWithActivity(L("Lese lokale Ordner …", "Reading local folders…")) {
            let fs = try await self.remote()
            // Große Ordner zu durchlaufen dauert – nicht auf dem Hauptthread, sonst steht die Oberfläche.
            let complete = await Task.detached {
                TransferPlanner.uploads(localURLs: urls, remoteDirectory: target, bookmarkID: bookmark.id)
            }.value
            try Task.checkCancellation()
            let selection = HiddenSelection.uploads(complete, localURLs: urls, remoteDirectory: target)
            guard let plan = self.resolveHidden(selection, direction: .upload) else { return }
            guard let records = try await self.resolveExisting(plan.records, fs: fs, direction: .upload) else { return }
            // Wurde alles übersprungen, gibt es nichts mehr zu tun – auch keine Ordner anzulegen.
            if records.isEmpty, !plan.records.isEmpty { return }
            // Angelegt werden nur Ordner, die noch gebraucht werden: für verbleibende Dateien und leere Ordner.
            // Ordner, deren Dateien alle übersprungen wurden, gibt es am Ziel schon.
            let directories = Self.neededDirectories(plan.directories, planned: plan.records, remaining: records)
            for (index, dir) in directories.enumerated() {
                try Task.checkCancellation()
                if directories.count > 3 {
                    self.activity = L("Lege Ordner auf dem Server an … (\(index + 1) von \(directories.count))",
                                      "Creating folders on the server… (\(index + 1) of \(directories.count))")
                }
                try await fs.createDirectories(dir)
            }
            await self.app.engine.enqueue(records)
            self.app.log.log(L("\(records.count) Datei(en) zum Hochladen nach \(target) eingereiht.",
                               "\(records.count) file(s) queued for upload to \(target)."))
            if records.isEmpty { await self.loadRemote() }
        }
    }

    func download(_ items: [FileItem], to directory: URL? = nil) {
        guard let bookmark, !items.isEmpty else { return }
        let target = directory ?? localURL
        performWithActivity(L("Lese Ordner auf dem Server …", "Reading folders on the server…")) {
            let fs = try await self.remote()
            let complete = try await TransferPlanner.downloadPlan(items: items, fs: fs, localDirectory: target, bookmarkID: bookmark.id)
            try Task.checkCancellation()
            let selection = HiddenSelection.downloads(complete, items: items, localDirectory: target)
            guard let plan = self.resolveHidden(selection, direction: .download) else { return }
            // Erst jetzt anlegen: Wer abbricht oder Verstecktes auslässt, bekommt dafür keine leeren Ordner.
            try TransferPlanner.createLocalDirectories(plan.directories)
            let planned = plan.records
            guard let records = try await self.resolveExisting(planned, fs: fs, direction: .download) else { return }
            await self.app.engine.enqueue(records)
            self.app.log.log(L("\(records.count) Datei(en) zum Herunterladen nach \(target.path) eingereiht.",
                               "\(records.count) file(s) queued for download to \(target.path)."))
            self.loadLocal()
        }
    }

    /// Entscheidet nach der Regel des Bookmarks, ob versteckte Einträge in Ordnern mitkommen. Gefragt wird nur,
    /// wenn sie gerade nicht angezeigt werden. `nil` = abgebrochen.
    private func resolveHidden(_ selection: HiddenSelection, direction: TransferDirection)
        -> (records: [TransferRecord], directories: [String])? {
        guard let finding = selection.finding else { return selection.result(includeHidden: true) }
        // Der Stand von jetzt, falls die Regel eben erst gemerkt wurde.
        let saved = bookmark.flatMap { current in app.bookmarks.first { $0.id == current.id } }
        var include: Bool
        switch (saved ?? bookmark)?.hiddenFilePolicy ?? .ask {
        case .include: include = true
        case .skip: include = false
        case .ask:
            if app.settings.showHiddenFiles {
                include = true
            } else {
                let before = activity
                activity = nil
                guard let answer = Prompt.hiddenFiles(finding, direction: direction, canRemember: saved != nil) else {
                    app.log.log(L("Übertragung abgebrochen: Es wurde nichts übertragen.", "Transfer cancelled: nothing was transferred."))
                    return nil
                }
                activity = before
                include = answer.include
                if answer.remember, var changed = saved {
                    changed.hiddenFilePolicy = include ? .include : .skip
                    try? app.save(changed, secret: nil)
                }
            }
        }
        if !include {
            let shown = finding.names.prefix(5).joined(separator: ", ")
            app.log.log(L("Versteckte Einträge ausgelassen: \(shown)\(finding.names.count > 5 ? " …" : "") (\(finding.files) Datei(en)).",
                          "Hidden items left out: \(shown)\(finding.names.count > 5 ? " …" : "") (\(finding.files) file(s))."))
        }
        return selection.result(includeHidden: include)
    }

    /// Ordner aus `directories`, die noch angelegt werden müssen: solche, unter denen eine verbleibende Datei
    /// liegt, und solche, für die von vornherein keine Datei geplant war (leere Ordner).
    nonisolated static func neededDirectories(_ directories: [String], planned: [TransferRecord], remaining: [TransferRecord]) -> [String] {
        func parents(_ records: [TransferRecord]) -> Set<String> {
            var result: Set<String> = []
            for record in records {
                var path = RemotePath.parent(record.remotePath)
                while !result.contains(path), path != "/", path != ".", !path.isEmpty {
                    result.insert(path)
                    path = RemotePath.parent(path)
                }
            }
            return result
        }
        let withPlanned = parents(planned), withRemaining = parents(remaining)
        return directories.filter { withRemaining.contains($0) || !withPlanned.contains($0) }
    }

    /// Wie `perform`, zeigt aber währenddessen `message` mit Abbrechen-Knopf im Fenster.
    private func performWithActivity(_ message: String, _ body: @escaping () async throws -> Void) {
        activityTask?.cancel()
        let token = UUID()
        activityToken = token
        activity = message
        activityTask = Task {
            do { try await body() } catch {
                if !(error is CancellationError), (error as? DodoError) != .cancelled {
                    app.log.log(error.userMessage, level: .error)
                    errorMessage = error.userMessage
                }
            }
            // Nur aufräumen, wenn inzwischen kein neuerer Vorgang läuft.
            if activityToken == token { activity = nil; activityTask = nil }
        }
    }

    /// Bricht die laufende Vorbereitung ab (Knopf in der Fortschrittsanzeige). Es wird nichts übertragen.
    func cancelActivity() {
        guard activityTask != nil else { return }
        activityTask?.cancel()
        activity = nil
        app.log.log(L("Vorbereitung abgebrochen: Es wurde nichts übertragen.", "Preparation cancelled: nothing was transferred."))
    }

    /// Prüft vor dem Einreihen, welche Ziele schon vorhanden sind, und entscheidet nach der Regel des Bookmarks –
    /// bei „Nachfragen“ per Dialog. Liefert die verbleibenden Aufträge oder `nil`, wenn der Nutzer abbricht.
    private func resolveExisting(_ records: [TransferRecord], fs: RemoteFileSystem, direction: TransferDirection) async throws -> [TransferRecord]? {
        let policy = bookmark?.existingFilePolicy ?? .ask
        // „Immer ersetzen“ braucht keine Prüfung – sie würde bei vielen Ordnern nur Zeit kosten.
        guard policy != .replace, !records.isEmpty else { return records }
        let checking = L("Prüfe, welche Dateien am Ziel schon vorhanden sind …", "Checking which files already exist at the destination…")
        activity = checking
        let conflicts = await TransferConflicts.find(records, fs: fs) { [weak self] done, total in
            guard total > 3 else { return }
            await MainActor.run {
                guard let self, self.activity != nil else { return }
                self.activity = checking + " " + L("(\(done) von \(total) Ordnern)", "(\(done) of \(total) folders)")
            }
        }
        try Task.checkCancellation()
        guard !conflicts.isEmpty else { return records }
        var choices: [UUID: ConflictChoice] = [:]
        var open: [TransferConflict] = []
        for conflict in conflicts {
            if let choice = TransferConflicts.choice(for: conflict, policy: policy) { choices[conflict.id] = choice } else { open.append(conflict) }
        }
        if !open.isEmpty {
            activity = nil
            let answer = await withCheckedContinuation { (continuation: CheckedContinuation<[UUID: ConflictChoice]?, Never>) in
                self.conflictPrompt = ConflictPrompt(conflicts: open, direction: direction, total: records.count, continuation: continuation)
            }
            guard let answer else {
                app.log.log(L("Übertragung abgebrochen: Es wurde nichts übertragen.", "Transfer cancelled: nothing was transferred."))
                return nil
            }
            choices.merge(answer) { _, new in new }
        }
        let skipped = choices.values.filter { $0 == .skip }.count
        if skipped > 0 {
            app.log.log(L("\(skipped) vorhandene Datei(en) übersprungen.", "\(skipped) existing file(s) skipped."))
        }
        activity = L("Bereite die Übertragung vor …", "Preparing the transfer…")
        let result = await TransferConflicts.apply(choices, to: records, fs: fs)
        if result.isEmpty, open.isEmpty {
            activity = nil
            // Ohne Dialog und ohne Übertragung sähe es so aus, als hätte der Befehl nichts getan.
            Prompt.info(title: L("Nichts zu übertragen", "Nothing to transfer"),
                        message: policy == .ask
                            ? L("Alle ausgewählten Dateien sind am Ziel schon vorhanden und identisch (gleiche Größe, gleiches Datum).",
                                "All selected files already exist at the destination and are identical (same size, same date).")
                            : L("Alle ausgewählten Dateien sind am Ziel schon vorhanden. Nach der Einstellung dieses Bookmarks („\(policy.displayName)“) wurde keine ersetzt.",
                                "All selected files already exist at the destination. According to this bookmark’s setting (“\(policy.displayName)”) none was replaced."))
        }
        return result
    }

    func uploadSelection() { upload(selectedLocal.map { URL(fileURLWithPath: $0.path) }) }
    func downloadSelection() { download(selectedRemote) }

    // MARK: Dateioperationen

    func newFolder(_ side: PaneSide) {
        guard let name = Prompt.text(title: L("Neuer Ordner", "New Folder"), defaultValue: L("Neuer Ordner", "New Folder"),
                                     confirm: L("Anlegen", "Create")), !name.isEmpty else { return }
        perform {
            switch side {
            case .local:
                try FileManager.default.createDirectory(at: self.localURL.appendingPathComponent(name), withIntermediateDirectories: false)
                self.loadLocal()
            case .remote:
                let path = RemotePath.join(self.remotePath, name)
                try await self.remote().createDirectory(path)
                self.app.log.log(L("Ordner angelegt: \(path)", "Folder created: \(path)"))
                await self.loadRemote()
            }
        }
    }

    func rename(_ item: FileItem, side: PaneSide) {
        guard let name = Prompt.text(title: L("„\(item.name)“ umbenennen", "Rename “\(item.name)”"), defaultValue: item.name,
                                     confirm: L("Umbenennen", "Rename")),
              !name.isEmpty, name != item.name, !name.contains("/") else { return }
        perform {
            switch side {
            case .local:
                let source = URL(fileURLWithPath: item.path)
                try FileManager.default.moveItem(at: source, to: source.deletingLastPathComponent().appendingPathComponent(name))
                self.loadLocal()
            case .remote:
                let target = RemotePath.join(RemotePath.parent(item.path), name)
                let fs = try await self.remote()
                if await fs.exists(target) { throw DodoError.alreadyExists(name) }
                try await fs.rename(from: item.path, to: target)
                self.app.log.log(L("Umbenannt: \(item.path) → \(name)", "Renamed: \(item.path) → \(name)"))
                await self.loadRemote()
            }
        }
    }

    func delete(_ items: [FileItem], side: PaneSide) {
        guard !items.isEmpty else { return }
        let what = items.count == 1 ? "„\(items[0].name)“" : L("\(items.count) Objekte", "\(items.count) items")
        switch side {
        case .local:
            if app.settings.confirmDeletes,
               !Prompt.confirm(title: L("\(what) in den Papierkorb legen?", "Move \(what) to the Trash?"), message: "",
                               confirm: L("In den Papierkorb", "Move to Trash")) { return }
            perform {
                for item in items { try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil) }
                self.loadLocal()
            }
        case .remote:
            // Auf dem Server gibt es keinen Papierkorb – deshalb hier immer nachfragen.
            guard Prompt.confirm(title: L("\(what) auf dem Server löschen?", "Delete \(what) on the server?"),
                                 message: L("Das Löschen auf dem Server kann nicht rückgängig gemacht werden. Ordner werden mit ihrem gesamten Inhalt gelöscht.",
                                            "Deleting on the server cannot be undone. Folders are deleted with all their contents."),
                                 confirm: L("Löschen", "Delete"), destructive: true) else { return }
            perform {
                let fs = try await self.remote()
                defer { Task { await self.loadRemote() } }
                for item in items {
                    try await fs.removeRecursively(item)
                    self.app.log.log(L("Gelöscht: \(item.path)", "Deleted: \(item.path)"))
                }
            }
        }
    }

    func duplicate(_ items: [FileItem], side: PaneSide) {
        perform {
            switch side {
            case .local:
                var names = Set(self.localItems.map(\.name))
                for item in items {
                    let name = uniqueCopyName(for: item.name, existing: names)
                    names.insert(name)
                    let source = URL(fileURLWithPath: item.path)
                    try FileManager.default.copyItem(at: source, to: source.deletingLastPathComponent().appendingPathComponent(name))
                }
                self.loadLocal()
            case .remote:
                let fs = try await self.remote()
                var names = Set(self.remoteItems.map(\.name))
                for item in items {
                    guard !item.isDirectory else {
                        throw DodoError.unsupported(L("Das Duplizieren von Ordnern auf dem Server", "Duplicating folders on the server"))
                    }
                    let name = uniqueCopyName(for: item.name, existing: names)
                    names.insert(name)
                    try await fs.duplicateFile(item.path, to: RemotePath.join(RemotePath.parent(item.path), name))
                    self.app.log.log(L("Dupliziert: \(item.path) → \(name)", "Duplicated: \(item.path) → \(name)"))
                }
                await self.loadRemote()
            }
        }
    }

    /// Verschiebt Remote-Einträge in einen anderen Remote-Ordner (Drag & Drop innerhalb der Liste).
    func moveRemote(_ paths: [String], into directory: String) {
        perform {
            let fs = try await self.remote()
            for path in paths where RemotePath.parent(path) != directory && path != directory {
                let target = RemotePath.join(directory, RemotePath.lastComponent(path))
                if await fs.exists(target) { throw DodoError.alreadyExists(target) }
                try await fs.rename(from: path, to: target)
                self.app.log.log(L("Verschoben: \(path) → \(target)", "Moved: \(path) → \(target)"))
            }
            await self.loadRemote()
        }
    }

    func moveLocal(_ urls: [URL], into directory: URL) {
        perform {
            for url in urls where url.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL {
                try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent(url.lastPathComponent))
            }
            self.loadLocal()
        }
    }

    func setPermissions(_ item: FileItem, mode: UInt16) {
        perform {
            try await self.remote().setPermissions(item.path, mode: mode)
            self.app.log.log(L("Berechtigungen von \(item.path) auf \(Permissions.octal(mode)) gesetzt.",
                               "Permissions of \(item.path) set to \(Permissions.octal(mode))."))
            await self.loadRemote()
        }
    }

    // MARK: Bearbeiten, Vorschau, Terminal, Archive

    private func cacheURL(for item: FileItem, purpose: String) throws -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ftp-dodo/\(purpose)/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent(item.name)
    }

    /// Lädt die Datei herunter, öffnet sie im gewählten Editor und lädt sie nach jedem Speichern wieder hoch.
    func editRemote(_ item: FileItem) {
        guard let bookmark, !item.isDirectory else { return }
        perform {
            let url = try self.cacheURL(for: item, purpose: "edit")
            let fs = try await self.remote()
            // Stand vor dem Herunterladen merken: Ändert jemand die Datei dazwischen, fällt es beim Speichern auf
            // (lieber eine Rückfrage zu viel als eine verlorene fremde Änderung).
            let baseline = (try? await RemoteEditGuard.currentSnapshot(fs, path: item.path)) ?? RemoteEditGuard.snapshot(of: item)
            try await fs.download(remotePath: item.path, to: url, resumeFrom: 0, progress: { _ in })
            self.app.watchEdit(localURL: url, remotePath: item.path, bookmarkID: bookmark.id, baseline: baseline)
            self.app.log.log(L("Zum Bearbeiten geöffnet: \(item.path). Beim Speichern wird automatisch hochgeladen.",
                               "Opened for editing: \(item.path). Saving uploads automatically."))
            let vsCode = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
            if self.app.settings.editor == .vsCode, let vsCode {
                try await NSWorkspace.shared.open([url], withApplicationAt: vsCode, configuration: .init())
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func preview(_ item: FileItem, side: PaneSide) {
        guard !item.isDirectory else { return }
        switch side {
        case .local: previewURL = URL(fileURLWithPath: item.path)
        case .remote:
            perform {
                let url = try self.cacheURL(for: item, purpose: "preview")
                try await self.remote().download(remotePath: item.path, to: url, resumeFrom: 0, progress: { _ in })
                self.previewURL = url
            }
        }
    }

    /// Öffnet eine SSH-Sitzung im Terminal. Die Anmeldung übernimmt dort ssh selbst (Agent, Schlüssel oder Passwortabfrage).
    func openTerminal() {
        guard let bookmark else { return }
        guard bookmark.kind == .sftp else {
            errorMessage = L("Ein Terminal gibt es nur für SFTP-Verbindungen (SSH).", "A terminal is only available for SFTP (SSH) connections.")
            return
        }
        if bookmark.agentForwarding {
            // Agent Forwarding lässt sich nicht per ssh://-Adresse verlangen – daher ein kleines Startskript.
            perform {
                let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ftp-dodo/terminal")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let script = directory.appendingPathComponent("\(bookmark.id.uuidString).command")
                func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                var command = "exec /usr/bin/ssh -A -p \(bookmark.port) "
                if !bookmark.username.isEmpty { command += "-l \(quoted(bookmark.username)) " }
                command += "-- \(quoted(bookmark.host))"
                try "#!/bin/sh\n\(command)\n".write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
                NSWorkspace.shared.open(script)
            }
            return
        }
        var components = URLComponents()
        components.scheme = "ssh"
        components.host = bookmark.host
        components.user = bookmark.username.isEmpty ? nil : bookmark.username
        components.port = bookmark.port == 22 ? nil : bookmark.port
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    /// Zeigt einen Suchtreffer in der Liste: wechselt in seinen Ordner und wählt ihn aus.
    func reveal(_ item: FileItem, side: PaneSide) {
        switch side {
        case .local:
            pendingLocalSelection = [item.path]
            navigateLocal(URL(fileURLWithPath: item.path).deletingLastPathComponent())
        case .remote:
            selectAfterLoad = item.path
            navigateRemote(RemotePath.parent(item.path))
        }
        activeSide = side
    }

    /// Öffnet den Abgleich-Dialog für einen überwachten Abgleich.
    func openSync(_ profile: SyncProfile) {
        navigateLocal(URL(fileURLWithPath: profile.localPath))
        navigateRemote(profile.remotePath)
        syncPreset = profile
        showSync = true
    }

    /// Verarbeitet `ftp-dodo://connect?bookmark=<Name>`.
    func handle(_ url: URL) {
        guard url.scheme == "ftp-dodo", url.host == "connect",
              let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "bookmark" })?.value,
              let bookmark = app.bookmarks.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            errorMessage = L("Zu dieser Adresse gibt es kein Bookmark: \(url.absoluteString)", "No bookmark matches this address: \(url.absoluteString)")
            return
        }
        connect(bookmark)
    }

    // MARK: Archive

    /// Zeigt den Inhalt eines ZIP-Archivs, ohne es zu entpacken. Archive auf dem Server werden dafür in den Cache geladen.
    func showZipContents(_ item: FileItem, side: PaneSide) {
        perform {
            var path = item.path
            if side == .remote {
                let url = try self.cacheURL(for: item, purpose: "preview")
                try await self.remote().download(remotePath: item.path, to: url, resumeFrom: 0, progress: { _ in })
                path = url.path
            }
            let text = try await Self.run("/usr/bin/unzip", ["-l", path], in: self.localURL)
            self.zipListing = ZipListing(name: item.name, text: text)
        }
    }

    // MARK: Als Laufwerk einbinden

    /// Bindet den Server im Finder ein. WebDAV und FTP kann macOS selbst; für SFTP braucht es macFUSE mit sshfs.
    func mount() {
        guard let bookmark else { return }
        switch bookmark.kind {
        case .webdav, .nextcloud, .ftp:
            var components = URLComponents()
            components.scheme = bookmark.kind == .ftp ? "ftp" : (bookmark.plainHTTP ? "http" : "https")
            components.host = bookmark.host
            components.port = bookmark.port
            components.path = bookmark.kind == .ftp ? "/" : remotePath
            guard let url = components.url else { return }
            let password = ((try? app.keychain.secret(for: bookmark.keychainAccount)) ?? nil) ?? ""
            app.log.log(L("Binde \(bookmark.host) im Finder ein …", "Mounting \(bookmark.host) in Finder…"))
            var request: AsyncRequestID?
            let options = NSMutableDictionary()
            NetFSMountURLAsync(url as CFURL, nil, bookmark.username as CFString, password as CFString, options, nil, &request,
                               DispatchQueue.main) { [weak self] status, _, mountpoints in
                guard let self else { return }
                if status == 0, let path = (mountpoints as? [String])?.first {
                    self.app.log.log(L("Eingebunden unter \(path).", "Mounted at \(path)."), level: .success)
                    NSWorkspace.shared.open(URL(fileURLWithPath: path))
                } else {
                    let reason = String(cString: strerror(status))
                    self.errorMessage = L("Das Einbinden ist fehlgeschlagen (\(reason)).", "Mounting failed (\(reason)).")
                }
            }
        case .sftp:
            guard let sshfs = ["/opt/homebrew/bin/sshfs", "/usr/local/bin/sshfs"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                errorMessage = L("Zum Einbinden von SFTP-Servern braucht macOS die Zusatzsoftware macFUSE mit sshfs. Sie ist auf diesem Mac nicht installiert.",
                                 "Mounting SFTP servers requires the add-on software macFUSE with sshfs. It is not installed on this Mac.")
                return
            }
            let path = remotePath
            perform {
                let mountpoint = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("ftp-dodo-Laufwerke/\(bookmark.displayName)", isDirectory: true)
                try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: true)
                let target = (bookmark.username.isEmpty ? "" : bookmark.username + "@") + bookmark.host + ":" + path
                var arguments = [target, mountpoint.path, "-p", String(bookmark.port), "-o", "reconnect,volname=\(bookmark.displayName)"]
                if bookmark.authMethod == .privateKey, !bookmark.privateKeyPath.isEmpty {
                    arguments += ["-o", "IdentityFile=\((bookmark.privateKeyPath as NSString).expandingTildeInPath)"]
                }
                _ = try await Self.run(sshfs, arguments, in: self.localURL)
                self.app.log.log(L("Eingebunden unter \(mountpoint.path).", "Mounted at \(mountpoint.path)."), level: .success)
                NSWorkspace.shared.open(mountpoint)
            }
        default:
            errorMessage = L("\(bookmark.kind.displayName) lässt sich nicht als Laufwerk einbinden.", "\(bookmark.kind.displayName) cannot be mounted as a drive.")
        }
    }

    func compress(_ items: [FileItem]) {
        guard let first = items.first else { return }
        perform {
            let name = items.count == 1 ? first.name : L("Archiv", "Archive")
            // Nie in ein vorhandenes Archiv packen: zip würde es ergänzen statt ein neues anzulegen.
            let target = self.localURL.appendingPathComponent(LocalFileSystem.freeName(name + ".zip", in: self.localURL))
            _ = try await Self.run("/usr/bin/zip", ["-r", "-q", target.path] + items.map(\.name), in: self.localURL)
            self.loadLocal()
        }
    }

    func extract(_ item: FileItem) {
        perform {
            // Nie in einen vorhandenen Ordner entpacken: ditto ersetzte dort gleichnamige Dateien.
            let target = self.localURL.appendingPathComponent(
                LocalFileSystem.freeName((item.name as NSString).deletingPathExtension, in: self.localURL))
            _ = try await Self.run("/usr/bin/ditto", ["-x", "-k", item.path, target.path], in: self.localURL)
            self.loadLocal()
        }
    }

    /// Startet ein Hilfsprogramm und liefert seine Ausgabe.
    private static func run(_ tool: String, _ arguments: [String], in directory: URL) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.currentDirectoryURL = directory
            let output = Pipe(), error = Pipe()
            process.standardOutput = output
            process.standardError = error
            try process.run()
            // Erst lesen, dann warten – sonst blockiert das Programm bei voller Pipe.
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let message = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw DodoError.localFile(message.isEmpty ? "\(tool) exit \(process.terminationStatus)" : message)
            }
            return text
        }.value
    }
}
