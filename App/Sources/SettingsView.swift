import SwiftUI
import DodoCore

struct SettingsView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        TabView {
            general.tabItem { Label(L("Allgemein", "General"), systemImage: "gearshape") }
            syncs.tabItem { Label(L("Abgleich", "Sync"), systemImage: "arrow.triangle.2.circlepath") }
            security.tabItem { Label(L("Sicherheit", "Security"), systemImage: "lock.shield") }
            privacy.tabItem { Label(L("Datenschutz", "Privacy"), systemImage: "hand.raised") }
            McpSettingsView().tabItem { Label(L("KI-Zugriff", "AI Access"), systemImage: "sparkles") }
        }
        .frame(width: 600, height: 520)
        .screenCaptureProtected(app.settings.hideFromScreenCapture)
    }

    private var general: some View {
        Form {
            Section(L("Darstellung", "Appearance")) {
                Toggle(L("Nur Server-Seite zeigen (Einzel-Fenster-Modus)", "Show server side only (single-pane mode)"), isOn: $app.settings.singlePaneMode)
                Toggle(L("Versteckte Dateien in den Listen anzeigen", "Show hidden files in the lists"), isOn: $app.settings.showHiddenFiles)
                Text(L("Betrifft nur die Anzeige. Ob versteckte Dateien übertragen werden, legst du im Bookmark fest.",
                       "Only affects what you see. Whether hidden files are transferred is set in the bookmark."))
                    .font(.callout).foregroundStyle(.secondary)
                Text(L("Hell und Dunkel folgen automatisch der Systemeinstellung.", "Light and dark follow the system setting automatically."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L("Übertragung", "Transfer")) {
                Stepper(L("Gleichzeitige Übertragungen pro Server (Standard): \(app.settings.defaultConcurrentTransfers)",
                          "Simultaneous transfers per server (default): \(app.settings.defaultConcurrentTransfers)"),
                        value: $app.settings.defaultConcurrentTransfers, in: 1...8)
                Text(L("Pro Bookmark lässt sich ein eigener Wert festlegen.", "Each bookmark can set its own value."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L("Bearbeiten", "Editing")) {
                Picker(L("Remote-Dateien öffnen mit", "Open remote files with"), selection: $app.settings.editor) {
                    ForEach(AppSettings.Editor.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle(L("Vor dem Löschen lokaler Dateien nachfragen", "Ask before deleting local files"), isOn: $app.settings.confirmDeletes)
            }
            UpdateSettingsSection()
        }
        .formStyle(.grouped)
    }

    private var syncs: some View {
        Form {
            Section(L("Überwachte Abgleiche", "Watched syncs")) {
                if app.syncProfiles.isEmpty {
                    Text(L("Noch keine. Im Abgleich-Dialog (⇧⌘S) „Diesen Abgleich überwachen“ einschalten.",
                           "None yet. Turn on “Watch this sync” in the sync dialog (⇧⌘S).")).foregroundStyle(.secondary)
                }
                ForEach(app.syncProfiles) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.bookmark(profile.bookmarkID)?.displayName ?? "?").bold()
                            Text("\(profile.localPath)  ⇄  \(profile.remotePath)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Text(L("alle \(profile.intervalMinutes) min · zuletzt geprüft: \(profile.lastChecked.map { shortDateFormatter.string(from: $0) } ?? "noch nie")",
                                   "every \(profile.intervalMinutes) min · last checked: \(profile.lastChecked.map { shortDateFormatter.string(from: $0) } ?? "never")"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("Entfernen", "Remove")) { app.delete(profile) }
                    }
                }
            }
            Section {
                Label(L("Geprüft wird nur, solange eine Verbindung zum Server besteht. Gefundene Unterschiede erscheinen als Hinweis im Fenster; übertragen oder gelöscht wird erst nach deiner Bestätigung in der Vorschau.",
                        "Checks only run while connected to the server. Differences appear as a notice in the window; nothing is transferred or deleted until you confirm the preview."),
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                Button(L("Jetzt alle prüfen", "Check all now")) { Task { await app.checkSyncProfiles(force: true) } }
            }
        }
        .formStyle(.grouped)
    }

    private var security: some View {
        Form {
            Section(L("Bildschirmaufnahme", "Screen capture")) {
                Toggle(L("Dialoge mit Zugangsdaten in Screenshots und Freigaben ausblenden", "Hide credential dialogs from screenshots and screen sharing"),
                       isOn: $app.settings.protectCredentialDialogs)
                Toggle(L("Alle ftp-dodo-Fenster ausblenden (Servernamen, Pfade, Dateilisten)", "Hide all ftp-dodo windows (server names, paths, file lists)"),
                       isOn: $app.settings.hideFromScreenCapture)
            }
            Section(L("Bekannte Server-Schlüssel", "Known server keys")) {
                if app.knownHosts.isEmpty {
                    Text(L("Noch keinem Server vertraut.", "No trusted servers yet.")).foregroundStyle(.secondary)
                }
                ForEach(app.knownHosts) { host in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(host.host):\(host.port)")
                            Text("\(host.keyType) · \(host.fingerprint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                        Spacer()
                        Button(L("Entfernen", "Remove")) { app.forget(host) }
                    }
                }
            }
            Section {
                Label(L("Passwörter und Passphrasen liegen ausschließlich im macOS-Schlüsselbund – nie in der Datenbank oder in Konfigurationsdateien.",
                        "Passwords and passphrases live only in the macOS keychain – never in the database or in configuration files."),
                      systemImage: "key")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var privacy: some View {
        Form {
            Section {
                Label(L("ftp-dodo sendet keine Nutzungsdaten. Bookmarks, Verlauf, Transferhistorie und Einstellungen liegen lokal in einer Datenbank auf diesem Mac.",
                        "ftp-dodo sends no usage data. Bookmarks, history, transfer history and settings are stored locally in a database on this Mac."),
                      systemImage: "checkmark.shield")
                LabeledContent(L("Speicherort", "Location")) {
                    Text(DodoDatabase.defaultURL.deletingLastPathComponent().path).font(.caption.monospaced()).textSelection(.enabled)
                }
                Button(L("Im Finder zeigen", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([DodoDatabase.defaultURL])
                }
            }
            Section(L("Verlauf", "History")) {
                Button(L("Verbindungsverlauf löschen", "Clear connection history")) {
                    try? app.db.clearHistory()
                    app.reload()
                }
                Button(L("Erledigte Übertragungen aus der Historie entfernen", "Remove finished transfers from history")) {
                    Task { await app.engine.clearFinished() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
