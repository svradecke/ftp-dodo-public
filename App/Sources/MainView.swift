import SwiftUI
import QuickLook
import DodoCore

struct MainView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var session: SessionModel
    @State private var search = ""

    init(app: AppState) {
        _session = StateObject(wrappedValue: SessionModel(app: app))
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(session: session, search: $search)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            Group {
                if session.focusMode {
                    FocusModeView(session: session)
                } else {
                    VStack(spacing: 0) {
                    PendingSyncBanner(session: session)
                    VSplitView {
                        // Die Dateilisten bekommen allen freien Platz; Warteschlange/Protokoll bleiben kompakt.
                        panes.frame(minHeight: 220, maxHeight: .infinity).layoutPriority(1)
                        if session.showBottomPanel {
                            BottomPanel(session: session).frame(minHeight: 110, idealHeight: 200, maxHeight: .infinity)
                                .rememberSplitPosition("bottomPanel", .trailingLength)
                        }
                    }
                    }
                }
            }
            .overlay {
                if let activity = session.activity { ActivityBanner(text: activity) { session.cancelActivity() } }
            }
            .toolbar { toolbar }
            .navigationTitle(session.bookmark?.displayName ?? "ftp-dodo")
            .navigationSubtitle(subtitle)
        }
        .searchable(text: $search, placement: .sidebar, prompt: L("Bookmarks durchsuchen", "Search bookmarks"))
        .focusedSceneObject(session)
        .screenCaptureProtected(app.settings.hideFromScreenCapture)
        .quickLookPreview($session.previewURL)
        .sheet(isPresented: $session.showQuickConnect) { QuickConnectView(session: session) }
        .sheet(item: $session.editingBookmark) { BookmarkEditor(bookmark: $0, session: session) }
        .sheet(isPresented: $session.showSync) { SyncSheet(session: session) }
        .sheet(isPresented: $session.showSearch) { SearchSheet(session: session) }
        .sheet(item: $session.zipListing) { ZipSheet(listing: $0) }
        .sheet(item: $session.conflictPrompt) { ConflictSheet(prompt: $0) }
        .onOpenURL { session.handle($0) }
        .sheet(item: $session.permissionsTarget) { item in
            PermissionsSheet(item: item) { session.setPermissions(item, mode: $0) }
        }
        .alert(L("Das hat nicht geklappt", "That didn’t work"), isPresented: Binding(
            get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? "")
        }
        .onChange(of: app.settings.showHiddenFiles) { _, _ in session.refresh() }
    }

    private var subtitle: String {
        guard let bookmark = session.bookmark else { return L("Nicht verbunden", "Not connected") }
        switch session.status {
        case .connected: return "\(bookmark.subtitle) · \(bookmark.kind.displayName)"
        case .connecting: return L("Verbinde …", "Connecting…")
        default: return bookmark.subtitle
        }
    }

    @ViewBuilder private var panes: some View {
        if app.settings.singlePaneMode {
            RemotePane(session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                // Gleiche Idealbreite, damit beide Hälften auch ohne Verbindung gleich groß bleiben.
                LocalPane(session: session).frame(minWidth: 280, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
                    .rememberSplitPosition("panes", .leadingFraction)
                RemotePane(session: session).frame(minWidth: 280, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            EncryptionBadge(session: session)
        }
        ToolbarItemGroup {
            Button { session.showQuickConnect = true } label: {
                Label(L("Schnell verbinden", "Quick Connect"), systemImage: "bolt.horizontal")
            }
            .help(L("Schnell verbinden (⌘K)", "Quick Connect (⌘K)"))

            Button { session.uploadSelection() } label: { Label(L("Hochladen", "Upload"), systemImage: "arrow.up.circle") }
                .disabled(!session.isConnected || session.localSelection.isEmpty)
                .help(L("Auswahl hochladen (⌘U)", "Upload selection (⌘U)"))
            Button { session.downloadSelection() } label: { Label(L("Herunterladen", "Download"), systemImage: "arrow.down.circle") }
                .disabled(!session.isConnected || session.remoteSelection.isEmpty)
                .help(L("Auswahl herunterladen (⌘D)", "Download selection (⌘D)"))
            Button { session.showSync = true } label: { Label(L("Synchronisieren", "Synchronize"), systemImage: "arrow.triangle.2.circlepath") }
                .disabled(!session.isConnected)
                .help(L("Ordner synchronisieren (⇧⌘S)", "Synchronize folders (⇧⌘S)"))
            Button { session.openTerminal() } label: { Label(L("Terminal", "Terminal"), systemImage: "terminal") }
                .disabled(!session.isConnected)
                .help(L("SSH-Terminal zu diesem Server öffnen (⇧⌘T)", "Open SSH terminal to this server (⇧⌘T)"))
            Button { app.settings.singlePaneMode.toggle() } label: {
                Label(L("Lokale Seite", "Local side"), systemImage: app.settings.singlePaneMode ? "rectangle" : "rectangle.split.2x1")
            }
            .help(L("Lokale Seite ein-/ausblenden (⇧⌘L)", "Show/hide local side (⇧⌘L)"))
            Button { session.focusMode.toggle() } label: {
                Label(L("Fokus", "Focus"), systemImage: session.focusMode ? "scope" : "circle.dashed")
            }
            .help(L("Fokus-Modus: nur die aktive Übertragung (⇧⌘F)", "Focus mode: only the active transfer (⇧⌘F)"))
            if session.isConnected {
                Button { session.disconnect() } label: { Label(L("Trennen", "Disconnect"), systemImage: "eject") }
                    .help(L("Verbindung trennen", "Disconnect"))
            }
        }
    }
}

/// Hinweis mitten im Fenster, solange die App etwas vorbereitet (Ordner lesen, vorhandene Dateien prüfen).
/// Ohne ihn sähe eine längere Prüfung aus, als reagiere die App nicht. Die Listen dahinter bleiben bedienbar.
struct ActivityBanner: View {
    let text: String
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
                .font(.headline).monospacedDigit()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Abbrechen", "Cancel"), action: onCancel)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: 420)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text)
    }
}

/// Zeigt jederzeit, ob die Verbindung verschlüsselt ist.
struct EncryptionBadge: View {
    @ObservedObject var session: SessionModel

    var body: some View {
        if session.isConnected, let bookmark = session.bookmark {
            let encrypted = session.fs?.isEncrypted ?? bookmark.isEncrypted
            Label(encrypted ? L("Verschlüsselt", "Encrypted") : L("Unverschlüsselt", "Not encrypted"),
                  systemImage: encrypted ? "lock.fill" : "lock.open.trianglebadge.exclamationmark")
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .fixedSize()
                .padding(.horizontal, 4)
                .foregroundStyle(encrypted ? .green : .red)
                .help(encrypted ? L("Daten und Zugangsdaten werden verschlüsselt übertragen (\(bookmark.kind.displayName)).",
                                    "Data and credentials are transferred encrypted (\(bookmark.kind.displayName)).")
                                : L("Achtung: Diese Verbindung überträgt alles im Klartext.", "Warning: this connection sends everything in clear text."))
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var session: SessionModel
    @Binding var search: String

    private func filtered(_ list: [Bookmark]) -> [Bookmark] {
        guard !search.isEmpty else { return list }
        return list.filter { Glob.matches($0.displayName + " " + $0.host + " " + $0.username + " " + $0.notes, pattern: search) }
    }

    var body: some View {
        List {
            if !filtered(app.favorites).isEmpty {
                Section(L("Favoriten", "Favorites")) { ForEach(filtered(app.favorites)) { row($0) } }
            }
            Section(L("Bookmarks", "Bookmarks")) {
                ForEach(filtered(app.bookmarks)) { row($0) }
                if app.bookmarks.isEmpty {
                    Text(L("Noch keine Bookmarks", "No bookmarks yet")).foregroundStyle(.secondary)
                }
            }
            if search.isEmpty, !app.recents.isEmpty {
                Section(L("Verlauf", "History")) { ForEach(app.recents) { row($0, compact: true) } }
            }
            Section(L("Aktivität", "Activity")) {
                Button { session.showBottomPanel = true; session.bottomTab = .queue; session.focusMode = false } label: {
                    Label(L("Warteschlange", "Queue"), systemImage: "list.bullet.rectangle")
                        .badge(app.transfers.filter { $0.record.state.isActive }.count)
                }
                Button { session.showBottomPanel = true; session.bottomTab = .log; session.focusMode = false } label: {
                    Label(L("Protokoll", "Log"), systemImage: "text.alignleft")
                }
            }
            .buttonStyle(.plain)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { session.editingBookmark = Bookmark() } label: { Label(L("Neues Bookmark", "New Bookmark"), systemImage: "plus") }
                    .buttonStyle(.borderless)
                    .help(L("Neues Bookmark (⌘B)", "New bookmark (⌘B)"))
                Spacer()
            }
            .padding(8)
        }
    }

    private func row(_ bookmark: Bookmark, compact: Bool = false) -> some View {
        Button { session.connect(bookmark) } label: {
            HStack(spacing: 8) {
                Image(systemName: bookmark.symbol)
                    .foregroundStyle(Color(hex: bookmark.colorHex))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(bookmark.displayName).lineLimit(1)
                    if !compact {
                        Text(bookmark.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if session.bookmark?.id == bookmark.id, session.isConnected {
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green)
                        .accessibilityLabel(L("verbunden", "connected"))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(bookmark.notes.isEmpty ? bookmark.subtitle : bookmark.notes)
        .contextMenu {
            Button(L("Verbinden", "Connect")) { session.connect(bookmark) }
            Button(L("Bearbeiten …", "Edit…")) { session.editingBookmark = bookmark }
            Button(bookmark.isFavorite ? L("Aus Favoriten entfernen", "Remove from Favorites") : L("Zu Favoriten", "Add to Favorites")) {
                app.toggleFavorite(bookmark)
            }
            Divider()
            Button(L("Löschen …", "Delete…"), role: .destructive) {
                if Prompt.confirm(title: L("Bookmark „\(bookmark.displayName)“ löschen?", "Delete bookmark “\(bookmark.displayName)”?"),
                                  message: L("Das gespeicherte Passwort wird auch aus dem Schlüsselbund entfernt.",
                                             "The stored password is removed from the keychain as well."),
                                  confirm: L("Löschen", "Delete"), destructive: true) {
                    if session.bookmark?.id == bookmark.id { session.disconnect() }
                    app.delete(bookmark)
                }
            }
        }
    }
}

struct BottomPanel: View {
    @ObservedObject var session: SessionModel
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $session.bottomTab) {
                    Text(L("Warteschlange", "Queue")).tag(SessionModel.BottomTab.queue)
                    Text(L("Protokoll", "Log")).tag(SessionModel.BottomTab.log)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if session.bottomTab == .queue { QueueSummary() } else {
                    Button(L("Exportieren …", "Export…")) { app.exportLog() }
                    Button(L("Leeren", "Clear")) { app.log.clear() }
                }
                Button { session.showBottomPanel = false } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless)
                    .help(L("Bereich ausblenden", "Hide panel"))
                    .accessibilityLabel(L("Bereich ausblenden", "Hide panel"))
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            // Füllt die ganze Höhe, auch wenn der Bereich größer gezogen wird als sein Inhalt.
            Group {
                if session.bottomTab == .queue { TransferQueueView() } else { LogView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
