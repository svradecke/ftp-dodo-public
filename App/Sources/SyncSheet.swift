import SwiftUI
import DodoCore
import DodoSync

/// Synchronisation mit Pflicht-Vorschau: Erst vergleichen, dann jede Änderung sehen und anpassen, dann ausführen.
struct SyncSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: SessionModel

    @State private var mode: SyncMode = .upload
    @State private var deleteOrphans = false
    @State private var includeHidden = true
    @State private var excludes = ".DS_Store, *.dodopart"
    @State private var actions: [SyncAction]?
    @State private var destination: [SyncEntry] = []
    @State private var deletionBlocked = false
    @State private var busy = false
    @State private var error: String?
    @State private var watch = false
    @State private var interval = 15

    private var existingProfile: SyncProfile? {
        guard let bookmark = session.bookmark else { return nil }
        return app.profile(bookmarkID: bookmark.id, local: session.localURL.path, remote: session.remotePath)
    }

    private var options: SyncOptions {
        SyncOptions(mode: mode, deleteOrphans: deleteOrphans, includeHidden: includeHidden,
                    excludePatterns: excludes.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Ordner synchronisieren", "Synchronize folders")).font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Label(L("Lokal", "Local"), systemImage: "laptopcomputer").foregroundStyle(.secondary)
                    Text(session.localURL.path).font(.body.monospaced()).lineLimit(1).truncationMode(.head)
                }
                GridRow {
                    Label(L("Server", "Server"), systemImage: "server.rack").foregroundStyle(.secondary)
                    Text(session.remotePath).font(.body.monospaced()).lineLimit(1).truncationMode(.head)
                }
            }
            HStack(spacing: 16) {
                Picker(L("Richtung", "Direction"), selection: $mode) {
                    ForEach(SyncMode.allCases) { Text($0.displayName).tag($0) }
                }
                .frame(maxWidth: 330)
                Toggle(L("Verwaiste Dateien am Ziel löschen", "Delete orphaned files at destination"), isOn: $deleteOrphans)
                    .disabled(mode == .twoWay)
                Toggle(L("Versteckte Dateien mit abgleichen", "Sync hidden files too"), isOn: $includeHidden)
                    .help(L("Aus: Versteckte Dateien werden weder verglichen noch übertragen.",
                            "Off: hidden files are neither compared nor transferred."))
            }
            HStack {
                Text(L("Ignorieren:", "Ignore:"))
                TextField("", text: $excludes).textFieldStyle(.roundedBorder)
                Button(actions == nil ? L("Vergleichen", "Compare") : L("Neu vergleichen", "Compare again"), action: compare)
                    .disabled(busy)
            }
            .onChange(of: mode) { _, _ in actions = nil; saveWatch() }
            .onChange(of: deleteOrphans) { _, _ in actions = nil; saveWatch() }
            HStack(spacing: 12) {
                Toggle(L("Diesen Abgleich überwachen", "Watch this sync"), isOn: $watch)
                    .onChange(of: watch) { _, _ in saveWatch() }
                Stepper(L("alle \(interval) Minuten prüfen", "check every \(interval) minutes"), value: $interval, in: 1...720)
                    .disabled(!watch)
                    .onChange(of: interval) { _, _ in saveWatch() }
                Spacer()
            }
            .help(L("Solange die Verbindung besteht, vergleicht ftp-dodo beide Ordner regelmäßig und meldet Unterschiede. Übertragen oder gelöscht wird erst, wenn du die Vorschau bestätigst.",
                    "While connected, ftp-dodo compares both folders regularly and reports differences. Nothing is transferred or deleted until you confirm the preview."))

            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if deletionBlocked {
                Label(mode == .upload
                      ? L("Der lokale Ordner ist leer, der Server-Ordner nicht. Deshalb wird nichts am Ziel gelöscht. Prüfe, ob der richtige Ordner gewählt und das Laufwerk verbunden ist.",
                          "The local folder is empty but the server folder is not. Nothing at the destination will be deleted. Check that the right folder is chosen and the drive is connected.")
                      : L("Der Server-Ordner ist leer, der lokale Ordner nicht. Deshalb wird nichts am Ziel gelöscht. Prüfe, ob der richtige Ordner gewählt ist.",
                          "The server folder is empty but the local folder is not. Nothing at the destination will be deleted. Check that the right folder is chosen."),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if let actions {
                    Text(summary(actions)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Abbrechen", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Synchronisieren", "Synchronize"), action: execute)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || (actions?.contains { $0.isEnabled } ?? false) == false)
            }
        }
        .padding(18)
        .frame(width: 860, height: 640)
        .onAppear {
            includeHidden = session.bookmark?.hiddenFilePolicy != .skip
            let preset = session.syncPreset ?? existingProfile
            session.syncPreset = nil
            if let preset {
                mode = SyncMode(rawValue: preset.mode) ?? .upload
                deleteOrphans = preset.deleteOrphans
                interval = preset.intervalMinutes
                watch = true
                // Aus einem Hinweis geöffnet: gleich vergleichen, sobald beide Ordner geladen sind.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { compare() }
            }
        }
    }

    private func saveWatch() {
        guard let bookmark = session.bookmark else { return }
        if watch {
            var profile = existingProfile ?? SyncProfile(bookmarkID: bookmark.id, localPath: session.localURL.path,
                                                         remotePath: session.remotePath, mode: mode.rawValue)
            profile.mode = mode.rawValue
            profile.deleteOrphans = deleteOrphans
            profile.intervalMinutes = interval
            app.save(profile)
        } else if let profile = existingProfile {
            app.delete(profile)
        }
    }

    @ViewBuilder private var content: some View {
        if busy {
            ProgressView(L("Vergleiche beide Seiten …", "Comparing both sides…"))
        } else if let actions {
            if actions.isEmpty {
                ContentUnavailableView(L("Alles ist synchron", "Everything is in sync"), systemImage: "checkmark.circle")
            } else {
                List {
                    ForEach(actions.indices, id: \.self) { index in
                        SyncRow(action: Binding(get: { self.actions![index] }, set: { self.actions![index] = $0 }))
                    }
                }
                .listStyle(.inset)
            }
        } else {
            ContentUnavailableView(L("Noch nicht verglichen", "Not compared yet"), systemImage: "arrow.triangle.2.circlepath",
                                   description: Text(L("„Vergleichen“ zeigt zuerst alle geplanten Änderungen. Nichts wird übertragen oder gelöscht, bevor du es bestätigst.",
                                                       "“Compare” first shows every planned change. Nothing is transferred or deleted before you confirm.")))
        }
    }

    private func summary(_ actions: [SyncAction]) -> String {
        let enabled = actions.filter(\.isEnabled)
        let up = enabled.filter { $0.operation == .upload }.count
        let down = enabled.filter { $0.operation == .download }.count
        let deletions = enabled.filter { $0.operation == .deleteLocal || $0.operation == .deleteRemote }.count
        let conflicts = enabled.filter { $0.operation == .conflict }.count
        return L("\(up) hochladen · \(down) herunterladen · \(deletions) löschen · \(conflicts) Konflikte",
                 "\(up) to upload · \(down) to download · \(deletions) to delete · \(conflicts) conflicts")
    }

    private func compare() {
        guard let fs = session.fs else { return }
        busy = true
        error = nil
        let (local, remote, options) = (session.localURL, session.remotePath, self.options)
        Task {
            do {
                let preview = try await SyncRunner.previewDetailed(fs: fs, localRoot: local, remoteRoot: remote, options: options)
                actions = preview.actions
                destination = preview.destination
                deletionBlocked = preview.deletionBlockedByEmptySource
            }
            catch { self.error = error.userMessage }
            busy = false
        }
    }

    /// Rückfrage vor dem Löschen am Ziel: Anzahl, Liste der Namen und – bei mehr als der Hälfte des Ziels – eine
    /// eigene Warnung. Vorgabe (↩) ist „Abbrechen“, damit ein Zeilenumbruch nichts löscht.
    private func confirmDeletion(_ deletion: SyncPlanner.DeletionSummary) -> Bool {
        let shown = deletion.names.prefix(12).map { "• " + $0 }.joined(separator: "\n")
        let more = deletion.names.count > 12
            ? L("\n… und \(deletion.names.count - 12) weitere", "\n… and \(deletion.names.count - 12) more") : ""
        let percent = Int((deletion.share * 100).rounded())
        let large = deletion.isLarge
            ? L("ACHTUNG: Das sind \(percent) % des Ziels (\(deletion.items) von \(deletion.destinationItems) Einträgen). Prüfe, ob Quelle und Ziel stimmen.\n\n",
                "WARNING: That is \(percent)% of the destination (\(deletion.items) of \(deletion.destinationItems) items). Check that source and destination are right.\n\n")
            : ""
        let where_ = deletion.onServer
            ? L("Auf dem Server wird endgültig gelöscht, das lässt sich nicht rückgängig machen.", "Deletions on the server are permanent and cannot be undone.")
            : L("Lokale Dateien wandern in den Papierkorb.", "Local files go to the Trash.")
        let alert = NSAlert()
        alert.alertStyle = deletion.isLarge ? .critical : .warning
        alert.messageText = L("\(deletion.items) Eintrag/Einträge am Ziel löschen?", "Delete \(deletion.items) item(s) at the destination?")
        alert.informativeText = large + where_ + "\n\n" + shown + more
        alert.addButton(withTitle: L("Abbrechen", "Cancel"))
        let button = alert.addButton(withTitle: L("Synchronisieren und löschen", "Synchronize and delete"))
        button.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func execute() {
        guard let fs = session.fs, let bookmark = session.bookmark, let actions else { return }
        if let deletion = SyncPlanner.deletionSummary(of: actions, destination: destination),
           !confirmDeletion(deletion) { return }
        busy = true
        let (local, remote) = (session.localURL, session.remotePath)
        Task {
            do {
                let result = try await SyncRunner.execute(actions, fs: fs, localRoot: local, remoteRoot: remote,
                                                          bookmarkID: bookmark.id, engine: app.engine, log: app.log)
                app.log.log(L("Synchronisation gestartet: \(result.transfers) Übertragungen, \(result.deletions) gelöscht, \(result.renames) umbenannt, \(result.skipped) übersprungen.",
                              "Synchronization started: \(result.transfers) transfers, \(result.deletions) deleted, \(result.renames) renamed, \(result.skipped) skipped."),
                            level: .success)
                if let profile = existingProfile { app.pendingSync[profile.id] = nil }
                session.refresh()
                dismiss()
            } catch {
                self.error = error.userMessage
                busy = false
            }
        }
    }
}

struct SyncRow: View {
    @Binding var action: SyncAction

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $action.isEnabled).labelsHidden()
                .accessibilityLabel(L("\(action.relativePath) einbeziehen", "Include \(action.relativePath)"))
            Image(systemName: symbol).foregroundStyle(color).frame(width: 20)
                .accessibilityLabel(title)
            VStack(alignment: .leading, spacing: 2) {
                Text(action.relativePath).lineLimit(1).truncationMode(.middle)
                Text("\(title) – \(action.reason.displayName)\(sizes)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if action.operation == .conflict {
                Picker("", selection: $action.conflictSource) {
                    Text(L("Lokal → Server", "Local → Server")).tag(SyncSide.local)
                    Text(L("Server → Lokal", "Server → Local")).tag(SyncSide.remote)
                }
                .labelsHidden().frame(width: 140)
                .accessibilityLabel(L("Richtung", "Direction"))
                Picker("", selection: $action.resolution) {
                    ForEach(ConflictResolution.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden().frame(width: 190)
                .accessibilityLabel(L("Konfliktlösung", "Conflict resolution"))
            }
        }
        .opacity(action.isEnabled ? 1 : 0.5)
    }

    private var sizes: String {
        guard let l = action.local, let r = action.remote, !action.isDirectory else { return "" }
        return L(" · lokal \(Format.bytes(l.size)), Server \(Format.bytes(r.size))", " · local \(Format.bytes(l.size)), server \(Format.bytes(r.size))")
    }

    private var title: String {
        switch action.operation {
        case .upload: L("Hochladen", "Upload")
        case .download: L("Herunterladen", "Download")
        case .deleteLocal: L("Lokal löschen", "Delete locally")
        case .deleteRemote: L("Auf dem Server löschen", "Delete on server")
        case .conflict: L("Konflikt", "Conflict")
        }
    }

    private var symbol: String {
        switch action.operation {
        case .upload: "arrow.up.circle"
        case .download: "arrow.down.circle"
        case .deleteLocal, .deleteRemote: "trash"
        case .conflict: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch action.operation {
        case .upload, .download: .accentColor
        case .deleteLocal, .deleteRemote: .red
        case .conflict: .orange
        }
    }
}
