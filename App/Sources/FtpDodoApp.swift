import SwiftUI
import DodoCore

@main
struct FtpDodoApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        // WindowGroup liefert mehrere Fenster, native Tabs (Fenster ▸ Alle Fenster zusammenführen) und Split View.
        WindowGroup {
            MainView(app: app)
                .environmentObject(app)
                .frame(minWidth: 900, minHeight: 560)
                .rememberWindowFrame("main")
                .onAppear { UpdaterModel.shared.start() }
        }
        .defaultSize(width: 1240, height: 780)
        .commands { DodoCommands(app: app) }

        Window(L("ftp-dodo-Hilfe", "ftp-dodo Help"), id: "help") {
            HelpView()
        }
        .defaultSize(width: 860, height: 600)

        Window(L("Lizenzen", "Licenses"), id: "licenses") {
            LicensesView()
        }
        .defaultSize(width: 860, height: 600)

        Settings {
            SettingsView().environmentObject(app)
        }
    }
}

/// Menübefehle mit Tastaturkürzeln. Sie wirken auf das vorderste Fenster (`FocusedObject`).
struct DodoCommands: Commands {
    @ObservedObject var app: AppState
    @FocusedObject private var session: SessionModel?

    private var side: PaneSide { session?.activeSide ?? .local }
    private var selection: [FileItem] {
        guard let session else { return [] }
        return side == .local ? session.selectedLocal : session.selectedRemote
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(L("Schnell verbinden …", "Quick Connect…")) { session?.showQuickConnect = true }
                .keyboardShortcut("k")
            Button(L("Neues Bookmark …", "New Bookmark…")) { session?.editingBookmark = Bookmark() }
                .keyboardShortcut("b")
            Button(L("Verbindung trennen", "Disconnect")) { session?.disconnect() }
                .keyboardShortcut("e")
                .disabled(session?.isConnected != true)
            Divider()
            Button(L("Neuer Ordner …", "New Folder…")) { session?.newFolder(side) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(side == .remote && session?.isConnected != true)
        }
        CommandMenu(L("Datei-Aktionen", "File Actions")) {
            Button(L("Umbenennen …", "Rename…")) { if let item = selection.first { session?.rename(item, side: side) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(selection.count != 1)
            Button(L("Duplizieren", "Duplicate")) { session?.duplicate(selection, side: side) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(selection.isEmpty)
            Button(L("Löschen", "Delete")) { session?.delete(selection, side: side) }
                .keyboardShortcut(.delete)
                .disabled(selection.isEmpty)
            Button(L("Berechtigungen …", "Permissions…")) { session?.permissionsTarget = selection.first }
                .keyboardShortcut("i")
                .disabled(side != .remote || selection.count != 1)
            Divider()
            Button(L("Vorschau", "Quick Look")) { if let item = selection.first { session?.preview(item, side: side) } }
                .keyboardShortcut("y")
                .disabled(selection.first?.isDirectory != false)
            Button(L("Im Editor bearbeiten", "Edit in Editor")) { if let item = selection.first { session?.editRemote(item) } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(side != .remote || selection.first?.isDirectory != false)
            Button(L("ZIP-Inhalt ansehen", "View ZIP Contents")) { if let item = selection.first { session?.showZipContents(item, side: side) } }
                .disabled(selection.count != 1 || RemotePath.fileExtension(selection.first?.path ?? "") != "zip")
            Divider()
            Button(L("In dieser Liste filtern", "Filter this list")) { session?.focusFilterToken += 1 }
                .keyboardShortcut("f")
            Button(L("In Unterordnern suchen …", "Search subfolders…")) { session?.showSearch = true }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button(L("Aktualisieren", "Reload")) { session?.refresh() }
                .keyboardShortcut("r")
        }
        CommandMenu(L("Übertragung", "Transfer")) {
            Button(L("Hochladen", "Upload")) { session?.uploadSelection() }
                .keyboardShortcut("u")
                .disabled(session?.isConnected != true || session?.localSelection.isEmpty != false)
            Button(L("Herunterladen", "Download")) { session?.downloadSelection() }
                .keyboardShortcut("d")
                .disabled(session?.isConnected != true || session?.remoteSelection.isEmpty != false)
            Button(L("Synchronisieren …", "Synchronize…")) { session?.showSync = true }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(session?.isConnected != true)
            Divider()
            Button(L("Alle pausieren", "Pause All")) { Task { await app.engine.pauseAll() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button(L("Alle fortsetzen", "Resume All")) { Task { await app.engine.resumeAll() } }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button(L("Erledigte entfernen", "Clear Finished")) { Task { await app.engine.clearFinished() } }
            Divider()
            Button(L("SSH-Terminal öffnen", "Open SSH Terminal")) { session?.openTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(session?.isConnected != true)
            Button(L("Im Finder als Laufwerk einbinden", "Mount as Drive in Finder")) { session?.mount() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(session?.isConnected != true)
        }
        CommandGroup(replacing: .help) { HelpMenuButton() }
        CommandGroup(replacing: .appInfo) {
            Button(L("Über ftp-dodo", "About ftp-dodo")) { AboutPanel.show() }
            UpdateMenuButton()
        }
        CommandGroup(after: .sidebar) {
            Button(app.settings.singlePaneMode ? L("Lokale Seite einblenden", "Show Local Side") : L("Lokale Seite ausblenden", "Hide Local Side")) {
                app.settings.singlePaneMode.toggle()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            Button(session?.focusMode == true ? L("Fokus-Modus beenden", "Leave Focus Mode") : L("Fokus-Modus", "Focus Mode")) {
                session?.focusMode.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            Button(L("Warteschlange und Protokoll ein-/ausblenden", "Toggle Queue and Log")) { session?.showBottomPanel.toggle() }
                .keyboardShortcut("j")
            Button(app.settings.showHiddenFiles ? L("Versteckte Dateien ausblenden", "Hide Hidden Files") : L("Versteckte Dateien einblenden", "Show Hidden Files")) {
                app.settings.showHiddenFiles.toggle()
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Divider()
        }
    }
}
