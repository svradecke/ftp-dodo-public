import AppKit
import SwiftUI
import DodoCore

/// Ein Hilfethema: Überschrift, Symbol und Absätze. Zeilen, die mit "• " beginnen, werden als Aufzählung gesetzt;
/// `**fett**` wird als Markdown ausgewertet.
struct HelpTopic: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let paragraphs: [String]

    func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query)
            || paragraphs.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

enum HelpContent {
    static var topics: [HelpTopic] {
        [
            HelpTopic(id: "start", title: L("Erste Schritte", "Getting Started"), symbol: "sparkles", paragraphs: [
                L("ftp-dodo überträgt Dateien zwischen deinem Mac und Servern. Links stehen die Dateien auf dem Mac, rechts die auf dem Server, darunter Warteschlange und Protokoll.",
                  "ftp-dodo transfers files between your Mac and servers. Your Mac’s files are on the left, the server’s on the right, with the queue and log below."),
                L("**So geht es los**", "**How to begin**"),
                L("• **⌘B** legt ein Bookmark an: Protokoll, Adresse, Benutzer und Anmeldung eintragen, dann „Sichern und verbinden“.",
                  "• **⌘B** creates a bookmark: enter protocol, address, user and sign-in, then choose “Save and connect”."),
                L("• **⌘K** verbindet schnell: Bookmark suchen oder `benutzer@server` eingeben und ↩ drücken.",
                  "• **⌘K** connects quickly: search a bookmark or type `user@server` and press ↩."),
                L("• Dateien von einer Seite auf die andere ziehen – oder auswählen und **⌘U** (hochladen) bzw. **⌘D** (herunterladen) drücken.",
                  "• Drag files from one side to the other – or select them and press **⌘U** (upload) or **⌘D** (download)."),
                L("• **⌘E** trennt die Verbindung.", "• **⌘E** disconnects."),
                L("**Voraussetzungen:** ein Mac mit Apple-Chip (M1 oder neuer) und macOS 14 oder neuer.",
                  "**Requirements:** a Mac with Apple silicon (M1 or later) and macOS 14 or later."),
            ]),
            HelpTopic(id: "bookmarks", title: L("Bookmarks und Anmeldung", "Bookmarks and Sign-In"), symbol: "bookmark", paragraphs: [
                L("Ein Bookmark merkt sich einen Server mit Protokoll, Adresse, Port, Benutzer, Startordnern, Farbe und Symbol. Bookmarks stehen in der Seitenleiste; ein Rechtsklick bietet Bearbeiten und Entfernen. Das Suchfeld der Seitenleiste filtert die Liste.",
                  "A bookmark remembers a server with protocol, address, port, user, start folders, colour and symbol. Bookmarks appear in the sidebar; right-click to edit or remove. The sidebar’s search field filters the list."),
                L("**Anmeldearten bei SFTP**", "**Sign-in methods for SFTP**"),
                L("• **Passwort** – wird im macOS-Schlüsselbund gespeichert.", "• **Password** – stored in the macOS keychain."),
                L("• **SSH-Schlüssel (Ed25519)** – Schlüsseldatei wählen, Passphrase falls gesetzt.",
                  "• **SSH key (Ed25519)** – choose the key file, plus passphrase if set."),
                L("• **System-SSH** – nutzt das SSH von macOS mit SSH-Agent, RSA-Schlüsseln, Einmalcodes (2FA) und `~/.ssh/config`. Rückfragen erscheinen als Dialog.",
                  "• **System SSH** – uses macOS’s own SSH with the SSH agent, RSA keys, one-time codes (2FA) and `~/.ssh/config`. Prompts appear as dialogs."),
                L("**Unbekannter Server:** Beim ersten Verbinden zeigt ftp-dodo den Fingerabdruck des Servers. Vergleiche ihn mit der Angabe deines Anbieters, bevor du zustimmst. Ändert sich der Schlüssel später, wird die Verbindung abgelehnt. Die Liste steht in den Einstellungen unter „Sicherheit“.",
                  "**Unknown server:** On first connection ftp-dodo shows the server’s fingerprint. Compare it with your provider’s information before you accept. If the key changes later, the connection is refused. The list is in Settings under “Security”."),
            ]),
            HelpTopic(id: "protocols", title: L("Protokolle", "Protocols"), symbol: "network", paragraphs: [
                L("• **SFTP** – verschlüsselt über SSH. Die übliche Wahl für Webserver und eigene Rechner.",
                  "• **SFTP** – encrypted over SSH. The usual choice for web servers and your own machines."),
                L("• **FTPS** – FTP mit TLS-Verschlüsselung. Das Zertifikat wird geprüft; für ein NAS lässt sich ein selbst signiertes Zertifikat zulassen.",
                  "• **FTPS** – FTP with TLS encryption. The certificate is verified; for a NAS you can allow a self-signed certificate."),
                L("• **FTP** – unverschlüsselt. Passwort und Dateien sind unterwegs lesbar; nur verwenden, wenn der Server nichts anderes kann.",
                  "• **FTP** – unencrypted. Password and files are readable in transit; only use it when the server offers nothing else."),
                L("• **WebDAV / Nextcloud** – über https. Ohne Verschlüsselung (http) nur zu Adressen im eigenen lokalen Netz.",
                  "• **WebDAV / Nextcloud** – over https. Without encryption (http) only to addresses on your own local network."),
                L("• **Amazon S3 / Backblaze B2** – mit Access Key ID und Secret Access Key. Ordner lassen sich dort nicht umbenennen; eine Datei darf höchstens 5 GB groß sein.",
                  "• **Amazon S3 / Backblaze B2** – with access key ID and secret access key. Folders cannot be renamed there; a file may be at most 5 GB."),
                L("Google Drive, OneDrive und Dropbox werden noch nicht unterstützt.", "Google Drive, OneDrive and Dropbox are not supported yet."),
            ]),
            HelpTopic(id: "files", title: L("Mit Dateien arbeiten", "Working with Files"), symbol: "doc.on.doc", paragraphs: [
                L("Die Befehle im Menü „Datei-Aktionen“ wirken auf die Seite, in der du zuletzt geklickt hast.",
                  "The commands in the “File Actions” menu apply to the side you clicked last."),
                L("• **Öffnen / eine Ebene hoch:** Doppelklick oder ⌘↓ / ⌘↑.", "• **Open / go up:** double-click or ⌘↓ / ⌘↑."),
                L("• **Neuer Ordner:** ⇧⌘N · **Umbenennen:** ↩ oder ⇧⌘R · **Löschen:** ⌘⌫ · **Duplizieren:** ⇧⌘D.",
                  "• **New folder:** ⇧⌘N · **Rename:** ↩ or ⇧⌘R · **Delete:** ⌘⌫ · **Duplicate:** ⇧⌘D."),
                L("• **Berechtigungen** (⌘I) ändert die Zugriffsrechte einer Datei auf dem Server.",
                  "• **Permissions** (⌘I) changes a server file’s access rights."),
                L("• **Vorschau:** Leertaste oder ⌘Y.", "• **Quick Look:** space bar or ⌘Y."),
                L("• **Im Editor bearbeiten** (⇧⌘O) lädt eine Server-Datei herunter und öffnet sie. Nach jedem Sichern lädt ftp-dodo sie wieder hoch – außer jemand anderes hat die Datei auf dem Server inzwischen geändert: Dann fragt ftp-dodo, ob du sie trotzdem überschreiben willst. Den Editor wählst du in den Einstellungen.",
                  "• **Edit in Editor** (⇧⌘O) downloads a server file and opens it. After each save ftp-dodo uploads it again – unless someone else changed the file on the server meanwhile: then ftp-dodo asks whether to overwrite it anyway. Choose the editor in Settings."),
                L("• **Filtern** (⌘F) grenzt die aktuelle Liste ein, auch mit Platzhaltern wie `*.jpg`. **In Unterordnern suchen:** ⌥⌘F.",
                  "• **Filter** (⌘F) narrows the current list, also with wildcards such as `*.jpg`. **Search subfolders:** ⌥⌘F."),
                L("• **ZIP-Inhalt ansehen** zeigt, was in einem Archiv steckt, ohne es zu entpacken.",
                  "• **View ZIP Contents** shows what an archive contains without unpacking it."),
                L("• **Versteckte Dateien** (Name beginnt mit einem Punkt) blendest du mit ⇧⌘. ein und aus.", "• Toggle **hidden files** (names starting with a dot) with ⇧⌘."),
                L("**Vier Schalter für versteckte Dateien**", "**Four switches for hidden files**"),
                L("• **Anzeigen:** Einstellungen ▸ Allgemein, „Versteckte Dateien in den Listen anzeigen“. Betrifft nur, was du siehst.",
                  "• **Show:** Settings ▸ General, “Show hidden files in the lists”. Only affects what you see."),
                L("• **Übertragen:** im Bookmark, „Versteckte Dateien mit übertragen“: Nachfragen, Immer oder Nie. Gilt, wenn du ganze Ordner hoch- oder herunterlädst.",
                  "• **Transfer:** in the bookmark, “Transfer hidden files too”: Ask, Always or Never. Applies when you upload or download whole folders."),
                L("• **Abgleichen:** im Fenster „Ordner synchronisieren“, „Versteckte Dateien mit abgleichen“. Gilt für diesen Abgleich; steht das Bookmark auf „Nie“, ist der Schalter zunächst aus.",
                  "• **Sync:** in the “Synchronize folders” window, “Sync hidden files too”. Applies to that sync; if the bookmark is set to “Never”, the switch starts off."),
                L("• **KI:** Einstellungen ▸ KI-Zugriff, „KI darf auf versteckte Dateien zugreifen“, je Server. Unabhängig von den anderen drei.",
                  "• **AI:** Settings ▸ AI Access, “AI may access hidden files”, per server. Independent of the other three."),
            ]),
            HelpTopic(id: "queue", title: L("Übertragen und Warteschlange", "Transfers and the Queue"), symbol: "arrow.up.arrow.down", paragraphs: [
                L("Jede Übertragung läuft über die Warteschlange unten im Fenster (⌘J blendet sie ein und aus). Dort siehst du Fortschritt, Geschwindigkeit und Fehler.",
                  "Every transfer runs through the queue at the bottom of the window (⌘J shows and hides it). It shows progress, speed and errors."),
                L("• **Pausieren und fortsetzen:** einzeln über die Knöpfe in der Zeile oder alle mit ⇧⌘P / ⌥⌘P.",
                  "• **Pause and resume:** individually with the buttons in the row or all with ⇧⌘P / ⌥⌘P."),
                L("• **Fortsetzen nach Abbruch:** Bricht die Verbindung ab oder wird die App beendet, steht die Übertragung auf „Pausiert“ oder „Fehlgeschlagen“ und setzt an der Abbruchstelle an. Uploads zu WebDAV und S3 beginnen von vorn.",
                  "• **Resuming after an interruption:** If the connection drops or the app quits, the transfer shows “Paused” or “Failed” and continues where it stopped. Uploads to WebDAV and S3 start over."),
                L("• **Versteckte Dateien mit übertragen:** Enthält ein Ordner Einträge, deren Name mit einem Punkt beginnt (etwa `.env`, `.git`, `.htaccess`), und sind versteckte Dateien gerade ausgeblendet, fragt ftp-dodo: auslassen oder mitkopieren – auf Wunsch für das Bookmark gemerkt. Im Bookmark lässt sich unter „Versteckte Dateien mit übertragen“ auch „Immer“ oder „Nie“ einstellen. Selbst ausgewählte Dateien werden immer übertragen, `.DS_Store` aus Ordnern nie.",
                  "• **Transfer hidden files too:** If a folder contains items whose name starts with a dot (such as `.env`, `.git`, `.htaccess`) and hidden files are not shown, ftp-dodo asks whether to leave them out or copy them – remembered for the bookmark if you like. In the bookmark, “Transfer hidden files too” can also be set to “Always” or “Never”. Files you select yourself are always transferred, `.DS_Store` inside folders never."),
                L("• **Datei am Ziel schon vorhanden:** Vor dem Hoch- oder Herunterladen zeigt ftp-dodo eine Liste der betroffenen Dateien mit Größe und Datum auf beiden Seiten. Je Datei oder für alle wählst du Ersetzen, Überspringen oder Beide behalten (die neue Datei heißt dann z. B. „bild 2.jpg“); „Nur neuere ersetzen“ ersetzt nur, wo die Quelle neuer ist. Identische Dateien werden ohne Rückfrage übersprungen. Im Bookmark lässt sich statt „Nachfragen“ auch „Immer ersetzen“, „Immer überspringen“ oder „Nur ersetzen, wenn die Quelle neuer ist“ festlegen.",
                  "• **File already exists at the destination:** Before uploading or downloading, ftp-dodo shows a list of the affected files with size and date on both sides. Per file or for all, choose Replace, Skip or Keep both (the new file is then named e.g. “bild 2.jpg”); “Replace newer only” replaces only where the source is newer. Identical files are skipped without asking. In the bookmark you can set “Always replace”, “Always skip” or “Replace only if the source is newer” instead of “Ask”."),
                L("• **Vorbereitung:** Bei vielen Dateien oder ganzen Ordnern prüft ftp-dodo zuerst, was am Ziel schon liegt. Solange zeigt ein Hinweis in der Fenstermitte, was gerade geschieht; „Abbrechen“ beendet die Vorbereitung, ohne etwas zu übertragen. Steht im Bookmark „Immer ersetzen“, entfällt diese Prüfung. Ist am Ende nichts zu übertragen, sagt ftp-dodo das und legt auch keine Ordner an.",
                  "• **Preparation:** With many files or whole folders, ftp-dodo first checks what already exists at the destination. Meanwhile a notice in the middle of the window shows what is happening; “Cancel” stops the preparation without transferring anything. If the bookmark is set to “Always replace”, this check is skipped. If nothing remains to transfer, ftp-dodo says so and creates no folders either."),
                L("• **Viele kleine Dateien** dauern vor allem wegen der Antwortzeit des Servers. Schneller wird es, wenn du im Bookmark die Zahl der gleichzeitigen Übertragungen erhöhst (bis 8).",
                  "• **Many small files** take long mainly because of the server’s response time. It gets faster if you raise the number of simultaneous transfers in the bookmark (up to 8)."),
                L("• **Gleichzeitige Übertragungen** stellst du im Bookmark ein, die **Priorität** einer Übertragung per Rechtsklick in der Warteschlange.",
                  "• Set **simultaneous transfers** in the bookmark and a transfer’s **priority** by right-clicking it in the queue."),
                L("• **Erledigte entfernen** räumt die Liste auf.", "• **Clear Finished** tidies the list."),
                L("Das Protokoll neben der Warteschlange hält fest, was wann geschehen ist, und lässt sich exportieren.",
                  "The log next to the queue records what happened when, and can be exported."),
            ]),
            HelpTopic(id: "integrity", title: L("Datensicherheit", "Data Integrity"), symbol: "checkmark.shield", paragraphs: [
                L("Grundsatz: lieber eine Fehlermeldung als eine still beschädigte Datei.",
                  "Principle: better an error message than a silently damaged file."),
                L("• Nach jeder Übertragung vergleicht ftp-dodo die Größe und prüft, ob sich die Quelle währenddessen geändert hat. Stimmt etwas nicht, wird die Kopie verworfen.",
                  "• After every transfer ftp-dodo compares the size and checks whether the source changed meanwhile. If something is off, the copy is discarded."),
                L("• Unfertige Dateien heißen `….dodopart`. Ein Upload ersetzt die vorhandene Datei auf dem Server erst, wenn er vollständig und geprüft ist.",
                  "• Unfinished files are named `….dodopart`. An upload replaces the existing file on the server only once it is complete and verified."),
                L("• Fortgesetzt wird nur, wenn die Quelle seit dem Start unverändert ist.",
                  "• A transfer is resumed only if the source is unchanged since it started."),
                L("**Kontrolle nach der Übertragung** (im Bookmark)", "**Check after transfer** (in the bookmark)"),
                L("• **Nur Größe vergleichen** – am schnellsten.", "• **Compare size only** – fastest."),
                L("• **Prüfsumme, wenn der Server sie liefert** (Standard) – SFTP berechnet SHA-256 auf dem Server, S3 liefert MD5. FTP, FTPS und WebDAV liefern keine Prüfsumme; dort bleibt es beim Größenvergleich.",
                  "• **Checksum if the server provides it** (default) – SFTP computes SHA-256 on the server, S3 supplies MD5. FTP, FTPS and WebDAV provide no checksum; there only the size is compared."),
                L("• **Immer Prüfsumme** – liefert der Server keine, liest ftp-dodo die Datei noch einmal zurück und vergleicht sie. Das dauert etwa doppelt so lange.",
                  "• **Always checksum** – if the server provides none, ftp-dodo reads the file back and compares it. This takes about twice as long."),
                L("Vorschau, das Herunterladen zum Bearbeiten und „Duplizieren“ laufen nicht über die Warteschlange und werden nicht per Prüfsumme kontrolliert.",
                  "Quick Look, downloading for editing and “Duplicate” do not run through the queue and are not verified by checksum."),
            ]),
            HelpTopic(id: "sync", title: L("Synchronisieren", "Synchronizing"), symbol: "arrow.triangle.2.circlepath", paragraphs: [
                L("**⇧⌘S** gleicht den lokalen Ordner mit dem Ordner auf dem Server ab. Verglichen werden die beiden Ordner, die gerade in den Listen geöffnet sind.",
                  "**⇧⌘S** synchronizes the local folder with the folder on the server. The two folders currently open in the lists are compared."),
                L("• **Richtung:** Lokal → Server, Server → Lokal oder Abgleich in beide Richtungen.",
                  "• **Direction:** local → server, server → local, or both ways."),
                L("• **Vorschau:** Erst „Vergleichen“ zeigt, was übertragen und was gelöscht würde. Einzelne Einträge lassen sich abwählen. Übertragen wird erst nach „Synchronisieren“.",
                  "• **Preview:** “Compare” first shows what would be transferred and deleted. You can deselect individual entries. Nothing is transferred until you choose “Synchronize”."),
                L("• **Verwaiste Dateien am Ziel löschen** ist ausgeschaltet, bis du es einschaltest; vor dem Löschen zeigt ftp-dodo Anzahl und Liste und fragt nach; löscht es mehr als die Hälfte des Ziels, warnt es eigens. Ist die Quelle leer (falscher Ordner, Laufwerk nicht verbunden), wird gar nichts gelöscht.",
                  "• **Delete orphaned files at destination** is off until you turn it on; before deleting, ftp-dodo shows the count and a list and asks; if more than half of the destination would go, it warns separately. If the source is empty (wrong folder, drive not connected), nothing is deleted at all."),
                L("• **Konflikte** (beide Seiten geändert) entscheidest du in der Vorschau.",
                  "• You decide **conflicts** (both sides changed) in the preview."),
                L("• **Diesen Abgleich überwachen** vergleicht bei bestehender Verbindung regelmäßig und meldet Unterschiede im Fenster. Übertragen wird auch dann erst nach deiner Bestätigung.",
                  "• **Watch this sync** compares regularly while connected and reports differences in the window. Even then nothing is transferred without your confirmation."),
            ]),
            HelpTopic(id: "windows", title: L("Fenster und Darstellung", "Windows and Appearance"), symbol: "macwindow", paragraphs: [
                L("• **Mehrere Fenster und Tabs:** ⌘N öffnet ein weiteres Fenster mit eigener Verbindung; „Fenster ▸ Alle Fenster zusammenführen“ macht daraus Tabs.",
                  "• **Multiple windows and tabs:** ⌘N opens another window with its own connection; “Window ▸ Merge All Windows” turns them into tabs."),
                L("• **Lokale Seite ausblenden** (⇧⌘L) zeigt nur den Server.", "• **Hide Local Side** (⇧⌘L) shows the server only."),
                L("• **Fokus-Modus** (⇧⌘F) zeigt nur die laufenden Übertragungen.", "• **Focus Mode** (⇧⌘F) shows only the running transfers."),
                L("• Größe und Position des Fensters, die Aufteilung der Bereiche und die Spaltenbreiten merkt sich ftp-dodo für das nächste Öffnen.",
                  "• ftp-dodo remembers the window’s size and position, the layout of its panes and the column widths for the next time it opens."),
                L("• Hell und Dunkel folgen der Systemeinstellung.", "• Light and dark follow the system setting."),
            ]),
            HelpTopic(id: "more", title: L("Terminal, Laufwerk, Kommandozeile", "Terminal, Drive, Command Line"), symbol: "terminal", paragraphs: [
                L("• **SSH-Terminal öffnen** (⇧⌘T) startet eine Terminal-Sitzung auf dem verbundenen SFTP-Server.",
                  "• **Open SSH Terminal** (⇧⌘T) starts a terminal session on the connected SFTP server."),
                L("• **Im Finder als Laufwerk einbinden** (⇧⌘M) nutzt die Funktionen von macOS: WebDAV lesend und schreibend, FTP nur lesend. SFTP braucht zusätzlich installiertes macFUSE mit sshfs.",
                  "• **Mount as Drive in Finder** (⇧⌘M) uses macOS’s own features: WebDAV read-write, FTP read-only. SFTP additionally needs macFUSE with sshfs installed."),
                L("• **Kommandozeile `dodo`** für Skripte: `dodo bookmarks`, `dodo ls`, `dodo get`, `dodo put`, `dodo rm`, `dodo sync`. `get` und `put` ersetzen vorhandene Dateien; `--skip-existing` lässt sie unberührt, `--newer-only` ersetzt nur, wenn die Quelle neuer ist. Sie nutzt dieselben Bookmarks und denselben Schlüsselbund. Sie liegt der geladenen App derzeit nicht bei, sondern wird aus dem Quelltext gebaut.",
                  "• **Command line `dodo`** for scripts: `dodo bookmarks`, `dodo ls`, `dodo get`, `dodo put`, `dodo rm`, `dodo sync`. `get` and `put` replace existing files; `--skip-existing` leaves them untouched, `--newer-only` replaces only if the source is newer. It uses the same bookmarks and keychain. It is currently not included in the downloaded app but built from the source code."),
                L("• **Adresse** `ftp-dodo://connect?bookmark=Name` verbindet aus Kurzbefehlen und anderen Programmen mit einem Bookmark.",
                  "• The **URL** `ftp-dodo://connect?bookmark=Name` connects to a bookmark from Shortcuts and other apps."),
            ]),
            HelpTopic(id: "privacy", title: L("Sicherheit und Datenschutz", "Security and Privacy"), symbol: "lock", paragraphs: [
                L("• **Passwörter, Passphrasen und Zugangsschlüssel** liegen ausschließlich im macOS-Schlüsselbund, nie in der Datenbank der App.",
                  "• **Passwords, passphrases and access keys** are stored only in the macOS keychain, never in the app’s database."),
                L("• **Bookmarks, Verlauf und Warteschlange** liegen lokal auf deinem Mac. ftp-dodo selbst sendet keine Daten an Dritte (Ausnahme, die du einschalten musst: der KI-Zugriff).",
                  "• **Bookmarks, history and queue** are stored locally on your Mac. ftp-dodo itself sends no data to third parties (one exception you have to turn on: AI access)."),
                L("• **Bildschirmaufnahme:** In den Einstellungen unter „Sicherheit“ lassen sich Dialoge mit Zugangsdaten oder alle Fenster in Screenshots und Bildschirmfreigaben ausblenden.",
                  "• **Screen capture:** In Settings under “Security” you can hide dialogs with credentials, or all windows, from screenshots and screen sharing."),
                L("• **Verbindungsverlauf** und **bekannte Server-Schlüssel** lassen sich in den Einstellungen löschen.",
                  "• **Connection history** and **known server keys** can be deleted in Settings."),
            ] + (UpdaterModel.isConfigured ? [
                L("• **Updates:** Im Menü „ftp-dodo“ sucht „Nach Updates suchen …“ nach einer neueren Version. Ob ftp-dodo das regelmäßig selbst tut, fragt es beim zweiten Start; dort lässt sich auch wählen, dass Updates von selbst geladen und installiert werden. Die regelmäßige Suche schaltest du in den Einstellungen unter „Allgemein“ ein und aus. Dabei wird nur die Versionsliste des Herstellers abgerufen; über dich oder deinen Mac wird nichts gesendet. Jedes Update wird vor der Installation auf seine Signatur geprüft.",
                  "• **Updates:** In the “ftp-dodo” menu, “Check for Updates…” looks for a newer version. Whether ftp-dodo does this regularly by itself is asked on the second launch; there you can also choose to have updates downloaded and installed automatically. Turn the regular check on and off in Settings under “General”. Only the developer’s version list is fetched; nothing about you or your Mac is sent. Every update’s signature is verified before it is installed."),
            ] : [])),
            HelpTopic(id: "ai", title: L("KI-Zugriff (MCP)", "AI Access (MCP)"), symbol: "wand.and.stars", paragraphs: [
                L("ftp-dodo bringt eine MCP-Schnittstelle mit. Damit kann ein KI-Programm wie Claude Code oder Claude Desktop auf deinen Servern lesen und – wenn du es erlaubst – schreiben. Sie ist ausgeschaltet, bis du sie einschaltest.",
                  "ftp-dodo includes an MCP interface. It lets an AI app such as Claude Code or Claude Desktop read on your servers and – if you allow it – write. It is off until you turn it on."),
                L("**Einrichten**",
                  "**Set up**"),
                L("• Einstellungen ▸ **KI-Zugriff**: den Hauptschalter einschalten.",
                  "• Settings ▸ **AI Access**: turn on the main switch."),
                L("• Jeden Server einzeln freigeben: „Nur lesen“ oder „Lesen und schreiben“, den Ordner auf dem Server und die lokalen Ordner wählen. Ohne lokalen Ordner gibt es kein Hoch- und Herunterladen.",
                  "• Share each server individually: “Read only” or “Read and write”, choose the server folder and the local folders. Without a local folder there are no uploads or downloads."),
                L("• Den angezeigten Befehl bzw. Konfigurationstext in dein KI-Programm übernehmen. ftp-dodo muss dafür nicht laufen. Liegt die App woanders, den Text neu kopieren.",
                  "• Copy the shown command or configuration into your AI app. ftp-dodo does not need to be running. If you move the app, copy the text again."),
                L("**Was die KI kann**",
                  "**What the AI can do**"),
                L("• Lesen: Ordner auflisten, suchen, Textdateien lesen, vergleichen, Prüfsummen vergleichen, in freigegebene Ordner herunterladen (ersetzt dort nichts).",
                  "• Read: list folders, search, read text files, compare folders, compare checksums, download into shared folders (replacing nothing there)."),
                L("• Schreiben: hochladen und herunterladen (Vorhandenes ersetzen nur auf ausdrückliche Anweisung), Textdateien schreiben, Ordner anlegen, umbenennen, eine vorher gezeigte Abgleich-Vorschau ausführen. Der Abgleich ersetzt dabei ältere Dateien der Zielseite.",
                  "• Write: upload and download (replacing existing files only when explicitly asked), write text files, create folders, rename, apply a sync preview shown before. Applying a sync replaces older files on the target side."),
                L("**Was nie geht**",
                  "**What it can never do**"),
                L("• Löschen, Passwörter lesen, Bookmarks ändern, neuen oder geänderten Server-Schlüsseln vertrauen, Befehle auf dem Server ausführen, Rechte ändern.",
                  "• Delete, read passwords, change bookmarks, trust new or changed server keys, run commands on the server, change permissions."),
                L("• Außerhalb der freigegebenen Ordner arbeiten oder Verknüpfungen folgen. Versteckte Dateien (etwa `.env`, `.ssh`) nur, wenn du „KI darf auf versteckte Dateien zugreifen“ einschaltest. Der Benutzerordner, die Library und Systemordner lassen sich nicht freigeben.",
                  "• Work outside the shared folders or follow links. Hidden files (such as `.env`, `.ssh`) only if you turn on “AI may access hidden files”. The home folder, Library and system folders cannot be shared."),
                L("• Je Aufruf höchstens 500 Dateien und 1 GB; Textdateien höchstens 1 MB.",
                  "• At most 500 files and 1 GB per call; text files at most 1 MB."),
                L("**Wichtig zu wissen**",
                  "**Good to know**"),
                L("• Dateinamen und gelesene Inhalte gehen an den Anbieter der KI.",
                  "• File names and file contents it reads are sent to the AI provider."),
                L("• Dateien auf einem Server können Texte enthalten, die eine KI als Anweisung missversteht. Gib deshalb nur frei, was nötig ist, am besten „Nur lesen“, und lass dein KI-Programm vor Änderungen nachfragen.",
                  "• Files on a server may contain text an AI mistakes for instructions. Share only what is needed, preferably “Read only”, and let your AI app ask before changes."),
                L("• Ein KI-Programm, das selbst Befehle auf deinem Mac ausführen darf, ist durch diese Freigaben nicht eingeschränkt – sie gelten nur für die Schnittstelle von ftp-dodo.",
                  "• An AI app that may run commands on your Mac itself is not limited by these settings – they only apply to ftp-dodo’s interface."),
                L("• Der Server-Schlüssel muss bekannt sein: einmal in der App verbinden. Einmalcodes (2FA) kann die Schnittstelle nicht beantworten.",
                  "• The server key has to be known: connect once in the app. The interface cannot answer one-time codes (2FA)."),
                L("• Alle Zugriffe stehen unter „KI-Zugriff“ im Protokoll.",
                  "• Every access is listed in the log under “AI Access”."),
            ]),
            HelpTopic(id: "trouble", title: L("Wenn etwas nicht klappt", "Troubleshooting"), symbol: "wrench.and.screwdriver", paragraphs: [
                L("• **Anmeldung schlägt fehl:** Benutzername, Passwort und Port prüfen. Bei RSA-Schlüsseln, SSH-Agent oder Einmalcodes die Methode „System-SSH“ wählen.",
                  "• **Sign-in fails:** check user name, password and port. For RSA keys, the SSH agent or one-time codes choose the “System SSH” method."),
                L("• **Server-Schlüssel hat sich geändert:** Die Verbindung wird zum Schutz abgelehnt. Erst beim Betreiber nachfragen; ist die Änderung gewollt, den alten Eintrag in den Einstellungen unter „Sicherheit“ entfernen.",
                  "• **Server key has changed:** the connection is refused for your protection. Ask the operator first; if the change is intended, remove the old entry in Settings under “Security”."),
                L("• **„… ist nach der Übertragung nicht identisch mit der Quelle“:** Die fehlerhafte Kopie wurde verworfen. „Erneut versuchen“ überträgt die Datei von vorn.",
                  "• **“… is not identical to the source after the transfer”:** the faulty copy was discarded. “Retry” transfers the file again from the start."),
                L("• **„… wurde während der Übertragung geändert“:** Die Datei wurde bearbeitet, während sie übertragen wurde. Warte, bis sie fertig geschrieben ist, und versuche es erneut.",
                  "• **“… was modified during the transfer”:** the file was edited while it was being transferred. Wait until it is fully written and try again."),
                L("• **Dateien mit der Endung `.dodopart` auf dem Server** gehören zu pausierten Uploads. Nach dem Fortsetzen oder Abbrechen verschwinden sie.",
                  "• **Files ending in `.dodopart` on the server** belong to paused uploads. They disappear after resuming or cancelling."),
                L("• **macOS fragt nach dem Schlüsselbund:** Nach dem Wechsel auf eine neue Version kann macOS einmal fragen, ob ftp-dodo auf ein gespeichertes Passwort zugreifen darf. Mit „Immer erlauben“ bleibt es bei dem einen Mal.",
                  "• **macOS asks about the keychain:** After switching to a new version, macOS may ask once whether ftp-dodo may access a saved password. With “Always Allow” it stays at that one time."),
            ] + (UpdaterModel.isConfigured ? [
                L("• **Die Suche nach Updates schlägt fehl:** Internetverbindung prüfen und später erneut versuchen. Die aktuelle Version gibt es auch auf der Website.",
                  "• **Checking for updates fails:** check your internet connection and try again later. The current version is also available on the website."),
            ] : []) + [
                L("• **Mehr Einzelheiten** stehen im Protokoll unten im Fenster (⌘J).", "• **More detail** is in the log at the bottom of the window (⌘J)."),
                L("**Kostenlos:** ftp-dodo ist kostenlos. Es gelten die Nutzungsbedingungen auf [fu-sion.info/ftp-dodo](https://fu-sion.info/ftp-dodo/). ftp-dodo ist Open Source unter der MIT-Lizenz; Nutzung, Änderung und Weitergabe sind nach dieser Lizenz erlaubt. Sicherheitsupdates gibt es für die jeweils neueste Version, solange die App angeboten wird – bei kostenlosen Apps mindestens 12 Monate nach der letzten Veröffentlichung. Kritische Sicherheitslücken beheben wir möglichst innerhalb von 7 Tagen. Den Quelltext findest du auf [GitHub](https://github.com/svradecke/ftp-dodo-public). Die Lizenzen der enthaltenen freien Software stehen im Menü „Hilfe“ unter „Lizenzen“.",
                  "**Free of charge:** ftp-dodo is free of charge. The terms of use at [fu-sion.info/ftp-dodo/en](https://fu-sion.info/ftp-dodo/en/) apply. ftp-dodo is open source under the MIT license; use, modification and redistribution are permitted under that license. Security updates are provided for the latest version for as long as the app is offered – for free apps at least 12 months after the last release. We aim to fix critical security issues within 7 days. The source code is on [GitHub](https://github.com/svradecke/ftp-dodo-public). The licenses of the included free software are in the “Help” menu under “Licenses”."),
                L("**Hilfe und Kontakt:** [fu-sion.info/ftp-dodo](https://fu-sion.info/ftp-dodo/) · [info@fu-sion.info](mailto:info@fu-sion.info). Hilfreich ist das exportierte Protokoll; es enthält keine Passwörter.",
                  "**Help and contact:** [fu-sion.info/ftp-dodo](https://fu-sion.info/ftp-dodo/en/) · [info@fu-sion.info](mailto:info@fu-sion.info). The exported log is helpful; it contains no passwords."),
            ]),
            HelpTopic(id: "keys", title: L("Tastaturkürzel", "Keyboard Shortcuts"), symbol: "keyboard", paragraphs: [
                L("**Verbindung**", "**Connection**"),
                L("• Schnell verbinden ⌘K · Neues Bookmark ⌘B · Trennen ⌘E · Neues Fenster ⌘N",
                  "• Quick Connect ⌘K · New Bookmark ⌘B · Disconnect ⌘E · New Window ⌘N"),
                L("**Dateien**", "**Files**"),
                L("• Neuer Ordner ⇧⌘N · Umbenennen ↩ / ⇧⌘R · Löschen ⌘⌫ · Duplizieren ⇧⌘D",
                  "• New Folder ⇧⌘N · Rename ↩ / ⇧⌘R · Delete ⌘⌫ · Duplicate ⇧⌘D"),
                L("• Berechtigungen ⌘I · Vorschau Leertaste / ⌘Y · Im Editor bearbeiten ⇧⌘O",
                  "• Permissions ⌘I · Quick Look Space / ⌘Y · Edit in Editor ⇧⌘O"),
                L("• Öffnen ⌘↓ · Ordner hoch ⌘↑ · Filtern ⌘F · Unterordner durchsuchen ⌥⌘F · Aktualisieren ⌘R",
                  "• Open ⌘↓ · Go up ⌘↑ · Filter ⌘F · Search subfolders ⌥⌘F · Reload ⌘R"),
                L("**Übertragung**", "**Transfer**"),
                L("• Hochladen ⌘U · Herunterladen ⌘D · Synchronisieren ⇧⌘S",
                  "• Upload ⌘U · Download ⌘D · Synchronize ⇧⌘S"),
                L("• Alle pausieren ⇧⌘P · Alle fortsetzen ⌥⌘P · SSH-Terminal ⇧⌘T · Als Laufwerk einbinden ⇧⌘M",
                  "• Pause All ⇧⌘P · Resume All ⌥⌘P · SSH Terminal ⇧⌘T · Mount as Drive ⇧⌘M"),
                L("**Darstellung**", "**View**"),
                L("• Lokale Seite ein/aus ⇧⌘L · Fokus-Modus ⇧⌘F · Warteschlange und Protokoll ⌘J · Versteckte Dateien ⇧⌘. · Hilfe ⌘?",
                  "• Local side on/off ⇧⌘L · Focus Mode ⇧⌘F · Queue and log ⌘J · Hidden files ⇧⌘. · Help ⌘?"),
            ]),
        ]
    }
}

/// Hilfefenster: Themen links, Text rechts, mit Suche über alle Themen.
struct HelpView: View {
    @State private var selection: String? = "start"
    @State private var query = ""

    private var topics: [HelpTopic] { HelpContent.topics.filter { $0.matches(query) } }

    var body: some View {
        NavigationSplitView {
            List(topics, selection: $selection) { topic in
                Label(topic.title, systemImage: topic.symbol).tag(topic.id)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            if let topic = topics.first(where: { $0.id == selection }) ?? topics.first {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(topic.title).font(.title.bold()).padding(.bottom, 4)
                        ForEach(Array(topic.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                            paragraphView(paragraph)
                        }
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
            } else {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: L("Hilfe durchsuchen", "Search Help"))
        .navigationTitle(L("ftp-dodo-Hilfe", "ftp-dodo Help"))
        .frame(minWidth: 680, minHeight: 420)
        .rememberWindowFrame("help")
    }

    @ViewBuilder
    private func paragraphView(_ text: String) -> some View {
        if text.hasPrefix("• ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(markdown(String(text.dropFirst(2))))
            }
            .accessibilityElement(children: .combine)
        } else if text.hasPrefix("**"), text.hasSuffix("**") {
            Text(markdown(text)).font(.headline).padding(.top, 8).accessibilityAddTraits(.isHeader)
        } else {
            Text(markdown(text))
        }
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Einträge im Hilfe-Menü: Hilfefenster und Lizenzen.
struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L("ftp-dodo-Hilfe", "ftp-dodo Help")) { openWindow(id: "help") }
            .keyboardShortcut("?")
        Button(L("Lizenzen", "Licenses")) { openWindow(id: "licenses") }
    }
}

/// Ein enthaltenes Paket mit seinem Lizenztext. Die Datei `Lizenz-<file>.txt` liegt in `App/Resources/` und wird
/// von `Scripts/copy-licenses.sh` aus dem Paket kopiert (LICENSE, bei Apache-2.0-Paketen gefolgt von NOTICE).
struct LicenseEntry: Identifiable, Hashable {
    let id: String
    let title: String
    let purpose: String

    var text: String {
        guard let url = Bundle.main.url(forResource: "Lizenz-\(id)", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    /// Alle Pakete, die im Programm stecken – dieselbe Liste wie in `Scripts/copy-licenses.sh`.
    static var all: [LicenseEntry] {
        [
            LicenseEntry(id: "BigInt", title: "BigInt", purpose: L("große Zahlen für SSH", "big numbers for SSH")),
            LicenseEntry(id: "Citadel", title: "Citadel", purpose: L("SFTP, mit bcrypt und Blowfish aus OpenBSD", "SFTP, with bcrypt and Blowfish from OpenBSD")),
            LicenseEntry(id: "GRDB", title: "GRDB", purpose: L("Datenbank für Bookmarks und Warteschlange", "database for bookmarks and queue")),
            LicenseEntry(id: "Sparkle", title: "Sparkle", purpose: L("Suche nach Updates", "update check")),
            LicenseEntry(id: "swift-asn1", title: "Swift ASN.1", purpose: L("Schlüsselformate", "key formats")),
            LicenseEntry(id: "swift-atomics", title: "Swift Atomics", purpose: L("Baustein von SwiftNIO", "building block of SwiftNIO")),
            LicenseEntry(id: "swift-collections", title: "Swift Collections", purpose: L("Baustein von SwiftNIO", "building block of SwiftNIO")),
            LicenseEntry(id: "swift-crypto", title: "Swift Crypto", purpose: L("Verschlüsselung, mit BoringSSL", "cryptography, with BoringSSL")),
            LicenseEntry(id: "swift-log", title: "Swift Log", purpose: L("Protokollierung", "logging")),
            LicenseEntry(id: "swift-nio", title: "SwiftNIO", purpose: L("Netzwerk", "networking")),
            LicenseEntry(id: "swift-nio-ssh", title: "SwiftNIO SSH", purpose: L("SSH-Protokoll", "SSH protocol")),
        ]
    }
}

/// Fenster „Lizenzen“ (Hilfe ▸ Lizenzen): Lizenztexte der enthaltenen freien Software im Wortlaut, je Paket mit
/// Überschrift. Die Lizenzen verlangen, dass ihr Text der App beiliegt.
struct LicensesView: View {
    @State private var selection: String? = LicenseEntry.all.first?.id

    var body: some View {
        NavigationSplitView {
            List(LicenseEntry.all, selection: $selection) { entry in
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                    Text(entry.purpose).font(.caption).foregroundStyle(.secondary)
                }
                .tag(entry.id)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            if let entry = LicenseEntry.all.first(where: { $0.id == selection }) ?? LicenseEntry.all.first {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("ftp-dodo enthält freie Software. Hier stehen ihre Lizenzen im Wortlaut.",
                               "ftp-dodo contains free software. Their licenses are reproduced here."))
                            .foregroundStyle(.secondary)
                        Text(entry.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(entry.text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(entry.id)
            }
        }
        .navigationTitle(L("Lizenzen", "Licenses"))
        .frame(minWidth: 680, minHeight: 420)
        .rememberWindowFrame("licenses")
    }
}

/// „Über ftp-dodo“: das übliche Fenster, ergänzt um den Hinweis, dass das Programm kostenlos ist.
@MainActor
enum AboutPanel {
    /// Seite mit Download, Hilfe, Datenschutz und Nutzungsbedingungen.
    static var website: URL { URL(string: L("https://fu-sion.info/ftp-dodo/", "https://fu-sion.info/ftp-dodo/en/"))! }

    /// Öffentliches Repository mit dem Quelltext.
    static let sourceCode = URL(string: "https://github.com/svradecke/ftp-dodo-public")!

    static func show() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ]
        let credits = NSMutableAttributedString(
            string: L("Kostenlose Software. Es gelten die Nutzungsbedingungen:\n",
                      "Free software, provided at no charge. The terms of use apply:\n"), attributes: base)
        var link = base
        link[.link] = website
        credits.append(NSAttributedString(string: website.absoluteString.replacingOccurrences(of: "https://", with: ""),
                                          attributes: link))
        credits.append(NSAttributedString(
            string: L("\nftp-dodo ist Open Source unter der MIT-Lizenz; Nutzung, Änderung und Weitergabe sind nach dieser Lizenz erlaubt.\nLizenzen enthaltener Software: Menü „Hilfe“ ▸ „Lizenzen“.",
                      "\nftp-dodo is open source under the MIT license; use, modification and redistribution are permitted under that license.\nLicenses of included software: menu “Help” ▸ “Licenses”."), attributes: base))
        credits.append(NSAttributedString(string: L("\nQuelltext auf GitHub: ", "\nSource code on GitHub: "), attributes: base))
        var sourceLink = base
        sourceLink[.link] = sourceCode
        credits.append(NSAttributedString(string: "github.com/svradecke/ftp-dodo-public", attributes: sourceLink))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }
}
