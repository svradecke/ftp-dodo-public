import SwiftUI
import DodoCore

struct BookmarkEditor: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: SessionModel
    @State private var bookmark: Bookmark
    @State private var secret = ""
    @State private var hasStoredSecret = false
    @State private var error: String?
    private let isNew: Bool

    static let symbols = ["server.rack", "globe", "externaldrive.connected.to.line.below", "cloud", "house", "building.2",
                          "shippingbox", "hammer", "paintbrush", "terminal", "lock.shield", "star"]
    static let colors = ["#3B82F6", "#10B981", "#F59E0B", "#EF4444", "#8B5CF6", "#EC4899", "#6B7280", "#14B8A6"]

    init(bookmark: Bookmark, session: SessionModel) {
        _bookmark = State(initialValue: bookmark)
        self.session = session
        isNew = !session.app.bookmarks.contains { $0.id == bookmark.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Server", "Server")) {
                    TextField(L("Name", "Name"), text: $bookmark.name, prompt: Text(L("z. B. Webserver Produktion", "e.g. Production web server")))
                    Picker(L("Protokoll", "Protocol"), selection: $bookmark.kind) {
                        ForEach(ProtocolKind.allCases) { kind in
                            Text(kind.isImplemented ? kind.displayName : "\(kind.displayName) – \(L("geplant", "planned"))").tag(kind)
                        }
                    }
                    .onChange(of: bookmark.kind) { old, new in
                        if bookmark.port == old.defaultPort { bookmark.port = new.defaultPort }
                    }
                    if !bookmark.kind.isImplemented {
                        Label(L("\(bookmark.kind.displayName) ist noch nicht umgesetzt: Dafür muss ftp-dodo beim Anbieter als App registriert sein.",
                                "\(bookmark.kind.displayName) is not implemented yet: ftp-dodo has to be registered as an app with the provider first."),
                              systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !bookmark.kind.isEncrypted {
                        Label(L("FTP überträgt Passwort und Dateien unverschlüsselt. Nimm SFTP oder FTPS, wenn der Server es anbietet.",
                                "FTP sends password and files unencrypted. Use SFTP or FTPS if the server offers it."),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    TextField(bookmark.kind.isObjectStorage ? L("Endpunkt", "Endpoint") : L("Adresse", "Host"), text: $bookmark.host,
                              prompt: Text(hostPrompt))
                        .autocorrectionDisabled()
                    TextField(L("Port", "Port"), value: $bookmark.port, format: .number.grouping(.never))
                    TextField(bookmark.kind.isObjectStorage ? L("Access Key ID", "Access key ID") : L("Benutzer", "User"), text: $bookmark.username,
                              prompt: Text(bookmark.kind == .ftp || bookmark.kind == .webdav ? L("leer = anonym", "empty = anonymous")
                                           : bookmark.authMethod == .systemSSH && bookmark.kind == .sftp ? L("leer = wie in ~/.ssh/config", "empty = as in ~/.ssh/config") : ""))
                        .autocorrectionDisabled()
                    if bookmark.kind.isObjectStorage {
                        TextField(L("Region", "Region"), text: $bookmark.region,
                                  prompt: Text(L("z. B. eu-central-1; leer = aus dem Endpunkt", "e.g. eu-central-1; empty = from endpoint")))
                            .autocorrectionDisabled()
                    }
                    if bookmark.kind.isHTTPBased {
                        Toggle(L("Ohne Verschlüsselung (http) – nur im eigenen lokalen Netz", "Without encryption (http) – only on your own local network"),
                               isOn: $bookmark.plainHTTP)
                            .onChange(of: bookmark.plainHTTP) { _, plain in
                                if bookmark.port == (plain ? 443 : 80) { bookmark.port = plain ? 80 : 443 }
                            }
                        if bookmark.plainHTTP {
                            Label(L("Passwort und Dateien gehen im Klartext über das Netz. macOS lässt das nur für Adressen im lokalen Netz zu.",
                                    "Password and files travel in clear text. macOS only allows this for local network addresses."),
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    }
                    if bookmark.kind.usesTLS, !bookmark.plainHTTP {
                        Toggle(L("Selbst signiertes Zertifikat akzeptieren (z. B. NAS)", "Accept self-signed certificate (e.g. NAS)"),
                               isOn: $bookmark.allowInvalidCertificate)
                        if bookmark.allowInvalidCertificate {
                            Label(L("Die Identität des Servers wird dann nicht geprüft. Nur für eigene Geräte verwenden.",
                                    "The server’s identity is then not verified. Use only for your own devices."),
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    }
                }
                Section(L("Anmeldung", "Authentication")) {
                    if bookmark.kind == .sftp {
                        Picker(L("Methode", "Method"), selection: $bookmark.authMethod) {
                            ForEach(AuthMethod.allCases) { Text($0.displayName).tag($0) }
                        }
                        if bookmark.authMethod != .password {
                            HStack {
                                TextField(L("Schlüsseldatei", "Key file"), text: $bookmark.privateKeyPath,
                                          prompt: Text(bookmark.authMethod == .systemSSH ? L("leer = Agent bzw. Standardschlüssel", "empty = agent or default keys") : "~/.ssh/id_ed25519"))
                                Button(L("Wählen …", "Choose…")) { chooseKey() }
                            }
                        }
                        if bookmark.authMethod == .systemSSH {
                            Label(L("Nutzt das ssh von macOS: SSH-Agent, Einmalcodes (2FA), Sicherheitsschlüssel, RSA, ProxyJump und Einträge aus ~/.ssh/config. Bekannte Server stehen in ~/.ssh/known_hosts.",
                                    "Uses macOS’s ssh: SSH agent, one-time codes (2FA), security keys, RSA, ProxyJump and entries from ~/.ssh/config. Known servers are kept in ~/.ssh/known_hosts."),
                                  systemImage: "info.circle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Toggle(L("Agent Forwarding im Terminal (ssh -A)", "Agent forwarding in Terminal (ssh -A)"), isOn: $bookmark.agentForwarding)
                    }
                    SecureField(secretLabel,
                                text: $secret,
                                prompt: Text(hasStoredSecret ? L("im Schlüsselbund gespeichert – leer lassen zum Beibehalten", "stored in keychain – leave empty to keep")
                                                             : L("wird im macOS-Schlüsselbund gespeichert", "stored in the macOS keychain")))
                    if hasStoredSecret {
                        Button(L("Gespeichertes Geheimnis aus dem Schlüsselbund entfernen", "Remove stored secret from the keychain"), role: .destructive) {
                            try? app.keychain.setSecret(nil, for: bookmark.keychainAccount)
                            hasStoredSecret = false
                        }
                    }
                }
                Section(L("Ordner und Übertragung", "Folders and transfer")) {
                    TextField(L("Startordner auf dem Server", "Start folder on server"), text: $bookmark.remoteStartPath,
                              prompt: Text(L("leer = Benutzerordner", "empty = home folder")))
                    HStack {
                        TextField(L("Lokaler Startordner", "Local start folder"), text: $bookmark.localStartPath,
                                  prompt: Text(L("leer = unverändert", "empty = unchanged")))
                        Button(L("Wählen …", "Choose…")) {
                            if let url = Prompt.chooseFolder(title: L("Lokaler Startordner", "Local start folder")) { bookmark.localStartPath = url.path }
                        }
                    }
                    Stepper(L("Gleichzeitige Übertragungen: \(bookmark.maxConcurrentTransfers)", "Simultaneous transfers: \(bookmark.maxConcurrentTransfers)"),
                            value: $bookmark.maxConcurrentTransfers, in: 1...8)
                    Picker(L("Kontrolle nach der Übertragung", "Check after transfer"), selection: $bookmark.verification) {
                        ForEach(TransferVerification.allCases) { Text($0.displayName).tag($0) }
                    }
                    Text(verificationHint)
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(L("Versteckte Dateien mit übertragen", "Transfer hidden files too"), selection: $bookmark.hiddenFilePolicy) {
                        ForEach(HiddenFilePolicy.allCases) { Text($0.displayName).tag($0) }
                    }
                    Text(L("Gilt, wenn du ganze Ordner hoch- oder herunterlädst. „Nachfragen“ fragt nur, wenn versteckte Dateien gerade ausgeblendet sind; sonst kommen sie mit. Einzeln ausgewählte Dateien werden immer übertragen, .DS_Store aus Ordnern nie.",
                           "Applies when you upload or download whole folders. “Ask” only asks while hidden files are not shown; otherwise they are included. Files you select yourself are always transferred, .DS_Store inside folders never."))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker(L("Datei am Ziel schon vorhanden", "File already exists at destination"), selection: $bookmark.existingFilePolicy) {
                        ForEach(ExistingFilePolicy.allCases) { Text($0.displayName).tag($0) }
                    }
                    Text(bookmark.existingFilePolicy == .ask
                         ? L("Vor dem Hoch- und Herunterladen erscheint eine Liste der betroffenen Dateien. Identische Dateien (gleiche Größe, gleiches Datum) werden ohne Rückfrage übersprungen.",
                             "Before uploading or downloading, a list of the affected files appears. Identical files (same size, same date) are skipped without asking.")
                         : L("Gilt für Hoch- und Herunterladen ohne Rückfrage. Die Synchronisation zeigt weiterhin ihre eigene Vorschau.",
                             "Applies to uploads and downloads without asking. Synchronization still shows its own preview."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section(L("Darstellung", "Appearance")) {
                    Toggle(L("Favorit", "Favorite"), isOn: $bookmark.isFavorite)
                    LabeledContent(L("Farbe", "Color")) {
                        HStack(spacing: 6) {
                            ForEach(Self.colors, id: \.self) { hex in
                                Button { bookmark.colorHex = hex } label: {
                                    Circle().fill(Color(hex: hex)).frame(width: 18, height: 18)
                                        .overlay(Circle().strokeBorder(.primary, lineWidth: bookmark.colorHex == hex ? 2 : 0))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("Farbe \(hex)", "Color \(hex)"))
                            }
                        }
                    }
                    LabeledContent(L("Symbol", "Symbol")) {
                        HStack(spacing: 4) {
                            ForEach(Self.symbols, id: \.self) { symbol in
                                Button { bookmark.symbol = symbol } label: {
                                    Image(systemName: symbol).frame(width: 22, height: 22)
                                        .background(bookmark.symbol == symbol ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(symbol)
                            }
                        }
                    }
                    TextField(L("Notizen", "Notes"), text: $bookmark.notes, axis: .vertical).lineLimit(2...4)
                }
            }
            .formStyle(.grouped)

            if let error { Text(error).foregroundStyle(.red).font(.callout).padding(.horizontal) }
            HStack {
                Spacer()
                Button(L("Abbrechen", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Sichern", "Save")) { save(connect: false) }.disabled(!bookmark.isValid)
                Button(L("Sichern und verbinden", "Save and connect")) { save(connect: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!bookmark.isValid || !bookmark.kind.isImplemented)
            }
            .padding()
        }
        .frame(width: 580, height: 680)
        .screenCaptureProtected(app.settings.protectCredentialDialogs || app.settings.hideFromScreenCapture)
        .onAppear {
            hasStoredSecret = ((try? app.keychain.secret(for: bookmark.keychainAccount)) ?? nil) != nil
        }
        .navigationTitle(isNew ? L("Neues Bookmark", "New Bookmark") : L("Bookmark bearbeiten", "Edit Bookmark"))
    }

    /// Sagt, was die gewählte Kontrolle bei diesem Protokoll tatsächlich tut.
    private var verificationHint: String {
        let always = L("Größe und unveränderte Quelle werden immer geprüft. ", "Size and an unchanged source are always checked. ")
        switch bookmark.verification {
        case .off:
            return always + L("Vertauschte Bytes bei gleicher Größe bleiben unentdeckt.", "Swapped bytes at the same size go unnoticed.")
        case .checksum:
            switch bookmark.kind {
            case .sftp:
                return always + L("Prüfsumme (SHA-256), wenn das Konto auf dem Server Befehle ausführen darf – sonst nur Größe.",
                                  "Checksum (SHA-256) if the account may run commands on the server – otherwise size only.")
            case .s3, .b2:
                return always + L("Prüfsumme (MD5) vom Server.", "Checksum (MD5) from the server.")
            default:
                return always + L("Dieses Protokoll liefert keine Prüfsumme: Für eine echte Kontrolle „Immer Prüfsumme“ wählen.",
                                  "This protocol provides no checksum: choose “Always checksum” for a real check.")
            }
        case .full:
            return always + L("Liefert der Server keine Prüfsumme, wird jede Datei noch einmal gelesen – das verdoppelt etwa die Übertragungszeit.",
                              "If the server provides no checksum, every file is read once more – this roughly doubles the transfer time.")
        }
    }

    private var hostPrompt: String {
        switch bookmark.kind {
        case .s3: "s3.eu-central-1.amazonaws.com"
        case .b2: "s3.eu-central-003.backblazeb2.com"
        case .nextcloud: "cloud.example.org"
        default: "example.org"
        }
    }

    private var secretLabel: String {
        if bookmark.kind.isObjectStorage { return L("Secret Access Key", "Secret access key") }
        if bookmark.kind == .nextcloud { return L("Passwort oder App-Passwort", "Password or app password") }
        guard bookmark.kind == .sftp else { return L("Passwort", "Password") }
        switch bookmark.authMethod {
        case .password: return L("Passwort", "Password")
        case .privateKey: return L("Passphrase (falls gesetzt)", "Passphrase (if any)")
        case .systemSSH: return L("Passwort oder Passphrase (optional)", "Password or passphrase (optional)")
        }
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url { bookmark.privateKeyPath = url.path }
    }

    private func save(connect: Bool) {
        bookmark.host = bookmark.host.trimmingCharacters(in: .whitespaces)
        do {
            try app.save(bookmark, secret: secret.isEmpty ? nil : secret)
            dismiss()
            if connect { session.connect(bookmark) }
        } catch {
            self.error = error.userMessage
        }
    }
}

/// ⌘K: Bookmarks, Favoriten und zuletzt verwendete Server durchsuchen – oder "benutzer@server[:port]" direkt eingeben.
struct QuickConnectView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: SessionModel
    @State private var query = ""
    @State private var selection: UUID?
    @FocusState private var focused: Bool

    private var results: [Bookmark] {
        // Reihenfolge: Favoriten, zuletzt verwendet, Rest – ohne Dubletten.
        var seen = Set<UUID>()
        let ordered = (app.favorites + app.recents + app.bookmarks).filter { seen.insert($0.id).inserted }
        guard !query.isEmpty else { return ordered }
        return ordered.filter { Glob.matches($0.displayName + " " + $0.host + " " + $0.username, pattern: query) }
    }

    /// "user@host", "user@host:2222" oder "sftp://user@host/pfad".
    static func parse(_ text: String) -> Bookmark? {
        var input = text.trimmingCharacters(in: .whitespaces)
        if input.lowercased().hasPrefix("sftp://") { input.removeFirst(7) }
        guard let at = input.firstIndex(of: "@"), at != input.startIndex else { return nil }
        let user = String(input[..<at])
        var rest = String(input[input.index(after: at)...])
        var path = ""
        if let slash = rest.firstIndex(of: "/") { path = String(rest[slash...]); rest = String(rest[..<slash]) }
        var port = 22
        if let colon = rest.lastIndex(of: ":"), let parsed = Int(rest[rest.index(after: colon)...]) {
            port = parsed
            rest = String(rest[..<colon])
        }
        guard !rest.isEmpty, !rest.contains(" "), (1...65535).contains(port) else { return nil }
        return Bookmark(name: "", kind: .sftp, host: rest, port: port, username: user, remoteStartPath: path)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "bolt.horizontal").foregroundStyle(.secondary)
                TextField(L("Bookmark suchen oder benutzer@server eingeben", "Search bookmarks or type user@server"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit(connect)
                    .autocorrectionDisabled()
            }
            .padding(14)
            Divider()
            List(selection: $selection) {
                if let adhoc = Self.parse(query) {
                    Label(L("Verbinden mit \(adhoc.subtitle) (SFTP)", "Connect to \(adhoc.subtitle) (SFTP)"), systemImage: "arrow.right.circle")
                        .tag(Optional<UUID>.none)
                }
                ForEach(results) { bookmark in
                    HStack {
                        Image(systemName: bookmark.symbol).foregroundStyle(Color(hex: bookmark.colorHex)).frame(width: 20)
                        VStack(alignment: .leading) {
                            Text(bookmark.displayName)
                            Text(bookmark.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if bookmark.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel(L("Favorit", "Favorite")) }
                        if app.recents.contains(where: { $0.id == bookmark.id }) {
                            Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel(L("zuletzt verwendet", "recently used"))
                        }
                    }
                    .tag(Optional(bookmark.id))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { selection = bookmark.id; connect() }
                }
            }
            .frame(minHeight: 220)
            Divider()
            HStack {
                Text(L("↩ verbinden · esc schließen", "↩ connect · esc close")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Schließen", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Verbinden", "Connect"), action: connect).keyboardShortcut(.defaultAction)
                    .disabled(results.isEmpty && Self.parse(query) == nil)
            }
            .padding(10)
        }
        .frame(width: 520, height: 380)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selection = results.first?.id }
    }

    private func connect() {
        if let id = selection, let bookmark = results.first(where: { $0.id == id }) {
            dismiss()
            session.connect(bookmark)
        } else if let adhoc = Self.parse(query) {
            app.registerAdhoc(adhoc)
            dismiss()
            session.connect(adhoc)
        } else if let first = results.first {
            dismiss()
            session.connect(first)
        }
    }
}
