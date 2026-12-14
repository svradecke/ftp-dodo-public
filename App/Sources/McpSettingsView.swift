import SwiftUI
import AppKit
import DodoCore

/// Einstellungen ▸ KI-Zugriff: Hauptschalter, Freigabe je Bookmark, Einrichtung des KI-Programms und Protokoll
/// der MCP-Schnittstelle.
struct McpSettingsView: View {
    @EnvironmentObject var app: AppState
    @State private var enabled = false
    @State private var grants: [UUID: McpGrant] = [:]
    @State private var entries: [McpLogEntry] = []
    @State private var error: String?

    /// Der Helfer, den das KI-Programm startet.
    private var helperPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dodo").path
    }

    var body: some View {
        Form {
            Section {
                Toggle(L("KI-Programmen den Zugriff erlauben (MCP)", "Allow AI apps to access servers (MCP)"),
                       isOn: Binding(get: { enabled }, set: { setEnabled($0) }))
                Label(L("Eine KI wie Claude kann dann auf den unten freigegebenen Servern lesen und – wenn du es erlaubst – schreiben. Dateinamen und gelesene Inhalte gehen dabei an den Anbieter der KI. Gelöscht wird nie.",
                        "An AI such as Claude can then read and – if you allow it – write on the servers shared below. File names and file contents it reads are sent to the AI provider. It never deletes anything."),
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
            }

            Section(L("Freigaben", "Shared servers")) {
                if app.bookmarks.isEmpty {
                    Text(L("Noch keine Bookmarks.", "No bookmarks yet.")).foregroundStyle(.secondary)
                }
                ForEach(app.bookmarks) { bookmark in grantRows(bookmark) }
            }
            .disabled(!enabled)

            Section(L("KI-Programm einrichten", "Set up your AI app")) {
                snippet(L("Claude Code (im Terminal ausführen)", "Claude Code (run in Terminal)"),
                        "claude mcp add --scope user ftp-dodo -- \(shellQuoted(helperPath)) mcp")
                snippet(L("Claude Desktop und andere (Konfigurationsdatei)", "Claude Desktop and others (configuration file)"),
                        configuration)
                Text(L("Beim ersten Zugriff auf ein Passwort fragt macOS möglicherweise, ob der Helfer „dodo“ den Schlüsselbund-Eintrag lesen darf.",
                       "On first access to a password, macOS may ask whether the helper “dodo” may read the keychain item."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section(L("Protokoll", "Log")) {
                if entries.isEmpty {
                    Text(L("Noch keine Zugriffe.", "No access yet.")).foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Image(systemName: entry.success ? "checkmark.circle" : "xmark.circle")
                                .foregroundStyle(entry.success ? .green : .orange)
                                .accessibilityLabel(entry.success ? L("ausgeführt", "done") : L("abgelehnt oder fehlgeschlagen", "refused or failed"))
                            Text("\(entry.tool)  \(entry.bookmark)").font(.callout.monospaced())
                            Spacer()
                            Text(shortDateFormatter.string(from: entry.date)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(entry.success ? entry.detail : entry.message + "  " + entry.detail)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            .help(entry.detail)
                    }
                }
                HStack {
                    Button(L("Aktualisieren", "Reload")) { load() }
                    Button(L("Protokoll löschen", "Clear log")) {
                        try? app.db.clearMcpLog()
                        load()
                    }
                    .disabled(entries.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load() }
    }

    @ViewBuilder
    private func grantRows(_ bookmark: Bookmark) -> some View {
        let grant = grants[bookmark.id] ?? McpGrant(bookmarkID: bookmark.id)
        Picker(selection: Binding(get: { grant.access }, set: { value in change(grant) { $0.access = value } })) {
            ForEach(McpAccess.allCases) { Text($0.displayName).tag($0) }
        } label: {
            Text(bookmark.displayName).bold()
            Text(bookmark.subtitle)
        }
        if grant.access != .off {
            Group {
                CommittedTextField(title: L("Ordner auf dem Server", "Server folder"), value: grant.remoteRoot,
                                   prompt: bookmark.remoteStartPath.isEmpty
                                       ? L("leer = Benutzerordner", "empty = home folder")
                                       : L("leer = \(bookmark.remoteStartPath)", "empty = \(bookmark.remoteStartPath)")) { value in
                    // Den Stand von jetzt ändern, nicht den beim Aufbau der Zeile.
                    change(grants[bookmark.id] ?? grant) { $0.remoteRoot = value }
                }
                LabeledContent(L("Lokale Ordner", "Local folders")) {
                    VStack(alignment: .trailing, spacing: 4) {
                        if grant.localFolders.isEmpty {
                            Text(L("keine – kein Hoch- und Herunterladen", "none – no uploads or downloads"))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(grant.localFolders, id: \.self) { folder in
                            HStack {
                                Text((folder as NSString).abbreviatingWithTildeInPath)
                                    .lineLimit(1).truncationMode(.middle).help(folder)
                                Button { change(grant) { $0.localFolders.removeAll { $0 == folder } } } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(L("Ordner entfernen", "Remove folder"))
                            }
                        }
                        Button(L("Ordner hinzufügen …", "Add folder…")) { addFolder(grant) }
                    }
                }
                Toggle(isOn: Binding(get: { grant.allowHidden }, set: { value in change(grant) { $0.allowHidden = value } })) {
                    Text(L("KI darf auf versteckte Dateien zugreifen", "AI may access hidden files"))
                    Text(L("Namen mit Punkt am Anfang, z. B. .env mit Passwörtern. Die KI kann sie dann lesen und bei „Lesen und schreiben“ auch ändern. Unabhängig von Anzeige und Übertragung.",
                           "Names starting with a dot, e.g. .env with passwords. The AI can then read them and, with “Read and write”, also change them. Independent of display and transfer."))
                }
            }
            .padding(.leading, 16)
        }
    }

    private func snippet(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button(L("Kopieren", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            Text(text).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var configuration: String {
        let object: [String: Any] = ["mcpServers": ["ftp-dodo": ["command": helperPath, "args": ["mcp"]]]]
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func load() {
        enabled = app.db.mcpEnabled()
        grants = Dictionary(((try? app.db.mcpGrants()) ?? []).map { ($0.bookmarkID, $0) }, uniquingKeysWith: { a, _ in a })
        entries = (try? app.db.mcpLog(limit: 50)) ?? []
    }

    private func setEnabled(_ value: Bool) {
        do {
            try app.db.setMcpEnabled(value)
            error = nil
        } catch {
            self.error = error.userMessage
        }
        load()
    }

    private func change(_ grant: McpGrant, _ edit: (inout McpGrant) -> Void) {
        var changed = grant
        edit(&changed)
        do {
            try app.db.save(changed)
            grants[changed.bookmarkID] = changed
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }

    private func addFolder(_ grant: McpGrant) {
        guard let url = Prompt.chooseFolder(title: L("Lokalen Ordner freigeben", "Share a local folder")) else { return }
        if let objection = McpLocalFolderPolicy.objection(to: url.path) {
            error = objection
            return
        }
        guard !grant.localFolders.contains(url.path) else { return }
        change(grant) { $0.localFolders.append(url.path) }
    }
}

/// Ein Textfeld, das erst beim Bestätigen oder Verlassen speichert. Beim Tippen von „/srv/www“ wäre sonst
/// kurz „/“ freigegeben.
private struct CommittedTextField: View {
    let title: String
    let value: String
    let prompt: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .autocorrectionDisabled()
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, new in if !focused { text = new } }
            .onSubmit(save)
            .onChange(of: focused) { _, now in if !now { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed != value { commit(trimmed) }
    }
}
