# ftp-dodo

Nativer Dateiübertragungs-Client für macOS (SwiftUI + AppKit): links lokale Dateien, rechts der Server, darunter die
Transfer-Warteschlange. Stand: **1.1.1** – SFTP (eingebaut und über das System-SSH), FTP, FTPS, WebDAV/Nextcloud,
S3/Backblaze B2, Warteschlange mit Fortsetzen, Synchronisation mit Vorschau, Kommandozeile `dodo`, MCP-Schnittstelle
für KI-Programme (seit Build 63).
Was noch fehlt, steht unter [Funktionsstand](#funktionsstand).

## Voraussetzungen

- macOS 14 oder neuer, Xcode 16 oder neuer (gebaut und getestet mit Xcode 27.2 / Swift 6.4)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) – nur nötig, wenn `project.yml` geändert wird

## Bauen und starten

```bash
xcodegen generate            # erzeugt ftp-dodo.xcodeproj aus project.yml (liegt bereits im Repository)
open ftp-dodo.xcodeproj      # in Xcode: Schema „ftp-dodo“, ⌘R
```

Oder ohne Xcode-Oberfläche:

```bash
xcodebuild -project ftp-dodo.xcodeproj -scheme ftp-dodo -configuration Debug -derivedDataPath .build/xcode build
open .build/xcode/Build/Products/Debug/ftp-dodo.app
```

Die App wird nur für Apple Silicon gebaut (arm64); auf Intel-Macs läuft sie nicht. Release-Build:

```bash
xcodebuild -project ftp-dodo.xcodeproj -scheme ftp-dodo -configuration Release -derivedDataPath .build/xcode build
lipo -archs .build/xcode/Build/Products/Release/ftp-dodo.app/Contents/MacOS/ftp-dodo
```

In den Programme-Ordner kommt die App mit:

```bash
Scripts/install.sh
```

Das Skript baut die Release-Version, ersetzt `/Applications/ftp-dodo.app` und meldet die App neu bei macOS an. Ohne
diese Anmeldung zeigt macOS nach dem Ersetzen weiter ein zwischengespeichertes leeres Symbol statt des Icons.
Mit einem Pfad als Argument installiert es eine schon gebaute App, ohne neu zu bauen, z. B. die beglaubigte:
`Scripts/install.sh .build/dist/ftp-dodo.app`.

Für die Weitergabe an andere Macs (außerhalb des App Store):

```bash
Scripts/release.sh
```

Das Skript baut die Release-Version, signiert sie mit dem Zertifikat „Developer ID Application“, lässt sie von Apple
beglaubigen, heftet den Beleg an die App und legt `.build/dist/ftp-dodo-<Version>-<Build>.zip` ab. Nur so startet
die App auf einem fremden Mac ohne Gatekeeper-Sperre. Voraussetzungen, beide im Schlüsselbund und nicht im Projekt:
das Zertifikat (anlegen kann es nur der Konto-Inhaber des Entwickler-Teams) und der Zugang zum Notardienst als Profil
`notary` (einmalig `xcrun notarytool store-credentials "notary"`). `SKIP_NOTARIZE=1` signiert nur,
`NOTARY_PROFILE=<name>` wählt ein anderes Profil.

### Kostenlose Abgabe und Lizenzen

ftp-dodo wird kostenlos abgegeben, ohne Registrierung, ohne Spenden-Knopf und ohne Nutzungsstatistik (Gründe in
`Docs/ARCHITEKTUR.md`). Der Hinweis steht unter „Über ftp-dodo“, in der Hilfe und auf der Website; dort stehen auch
die Nutzungsbedingungen (Haftung, kein Anspruch auf Support und Updates). ftp-dodo ist Open Source unter der
MIT-Lizenz (siehe „Lizenz“).

Die Lizenzen der enthaltenen freien Software verlangen, dass ihr Text der App beiliegt. Je Paket liegt eine Datei
`App/Resources/Lizenz-<Paket>.txt` im Projekt (die Datei `LICENSE` aus dem Paket, bei Apache-2.0-Paketen gefolgt von
`NOTICE`; bei Citadel zusätzlich die Hinweise zu bcrypt und Blowfish aus den Quelldateien). Die App zeigt sie unter
Hilfe ▸ Lizenzen. Enthalten sind: BigInt, Citadel, GRDB, Sparkle, Swift ASN.1, Swift Atomics, Swift Collections,
Swift Crypto, Swift Log, SwiftNIO, SwiftNIO SSH. Swift System steht in `Package.resolved`, wird auf dem Mac aber
nicht ins Programm gebunden.

Citadel liegt als Kopie mit einer Korrektur im Projekt (`Vendor/Citadel`, siehe `LIESMICH.md` dort); seine Lizenz
kommt von dort. Wechselt die Version eines Pakets (`Package.resolved`), einmal bauen und die Dateien neu kopieren:

```bash
Scripts/copy-licenses.sh
```

Kommt ein Paket hinzu oder fällt eines weg: die Liste im Skript, `LicenseEntry.all` in `App/Sources/HelpView.swift`
und Punkt 4 der Nutzungsbedingungen auf der Website anpassen, danach `xcodegen generate`.

### Lizenz

Der eigene Code von ftp-dodo steht unter der **MIT-Lizenz** (`LICENSE`, © 2026 Stephan van Radecke). Nutzung,
Änderung und Weitergabe sind nach dieser Lizenz erlaubt. Die enthaltene Software Dritter behält ihre eigenen Lizenzen
(MIT und Apache 2.0); die Übersicht steht in `THIRD-PARTY-NOTICES.md`, die Lizenztexte in `App/Resources/`. Die
Kopien in `Vendor/` tragen ihre Lizenz und ihre Änderungen (`LIESMICH.md` dort).

### GitHub-Release

Nach jeder Veröffentlichung, sobald alles committet und gepusht ist:

```bash
Scripts/github-release.sh
```

Das Skript setzt den Tag `v<Version>-<Build>` auf den aktuellen Stand, legt dazu ein GitHub-Release an (oder erneuert
es), markiert es als neuestes und hängt das beglaubigte ZIP aus `.build/dist/` an. Der Text stammt aus dem deutschen
Teil von `Docs/NEUERUNGEN.html`. Es verweigert den Dienst bei nicht beglaubigter App, ungesicherten Änderungen oder
ungepushtem `main`. Das Repository ist privat; das Release ist ein Archiv, der öffentliche Download liegt auf der Website.

### Updates (Sparkle)

Für den Direktvertrieb ist der Updater [Sparkle](https://sparkle-project.org) eingebaut: Menü „ftp-dodo“ ▸ „Nach
Updates suchen …“ und in den Einstellungen unter „Allgemein“ der Abschnitt „Aktualisierung“. Die Versionsliste liegt unter
`https://fu-sion.info/ftp-dodo/updates/appcast.xml` (`SPARKLE_FEED_URL` in `project.yml`). Diese Adresse steckt in jeder
ausgelieferten App und darf sich nicht mehr ändern. Ist sie leer, bleibt der Updater aus: Dann gibt es weder Menüpunkt
noch Einstellung, und die App nimmt von sich aus keinen Kontakt auf (so ließe sich eine App-Store-Fassung bauen).

`Scripts/release.sh` legt bei jeder Veröffentlichung das ZIP zusätzlich nach
`.build/dist/updates/` und schreibt dort `appcast.xml` (mit Signatur je Update und kleinen Differenz-Dateien zu
früheren Builds). Der Inhalt dieses Ordners gehört an die Stelle im Netz, auf die die Adresse zeigt; das Hochladen ist
nicht Teil des Skripts (Ablauf in `CLAUDE.md`, „Website“). Frühere ZIPs im Ordner lassen, sonst verschwinden sie aus der Liste.

**Hinweise zur Version:** Was das Update-Fenster unter „Eine neue Version ist verfügbar“ zeigt, steht in
`Docs/NEUERUNGEN.html` (deutsch und englisch, neueste Fassung oben). Vor jeder Veröffentlichung dort den Abschnitt „Neu
in dieser Fassung“ anpassen; das Skript bettet die Datei in den neuen Eintrag der Versionsliste ein. Die Kopien
`ftp-dodo-<Version>-<Build>.html` in `.build/dist/updates/` liegen lassen (sonst verlieren ältere Einträge ihren Text);
auf den Server müssen sie nicht. `DIST_DIR=<ordner>` lenkt die Ausgabe um, damit ein Probelauf die echte Versionsliste
nicht verändert.

Mit `WEB_DIR=<Ordner der ftp-dodo-Seite in der lokalen Kopie der Website> Scripts/release.sh` kopiert das Skript die
Update-Dateien zusätzlich dorthin (`updates/`) und setzt auf der deutschen und englischen Seite den Download-Link und
die Versionsangabe (`<span class="ver">`) auf die neue Fassung. Die Seiten selbst (Download, Hilfe, Datenschutz,
Nutzungsbedingungen) liegen nur in der Website, nicht in diesem Projekt.

Die App prüft jedes Update zweifach: gegen den öffentlichen Update-Schlüssel (`SPARKLE_PUBLIC_KEY` in `project.yml`,
kein Geheimnis) und gegen die Developer-ID-Signatur. Der private Schlüssel liegt nur im Schlüsselbund dieses Macs
(Eintrag „Private key for signing Sparkle updates“). Geht er verloren, können installierte Apps keine Updates mehr
annehmen – deshalb gesichert aufbewahren (`generate_keys -x <datei>` exportiert ihn, die Datei gehört nicht ins Projekt).

Probelauf ohne Netz: `SKIP_NOTARIZE=1 DIST_DIR=/tmp/dodo-probe SPARKLE_FEED_URL=http://localhost:8765/appcast.xml Scripts/release.sh` zweimal,
die erste App beiseitelegen, den Ordner `updates/` darin mit `python3 -m http.server 8765` ausliefern und in der ersten App
nach Updates suchen.

Zum Ausprobieren ohne die echten Daten: `DODO_DB=<pfad>` lässt App und Kommandozeile eine andere Datenbank verwenden,
z. B. `open --env DODO_DB=/tmp/test.sqlite .build/xcode/Build/Products/Debug/ftp-dodo.app`.

## Tests

```bash
swift test
```

Das sind 112 Unit-Tests (Pfadlogik, Datenbank, Warteschlange, Resume, Datensicherheit, vorhandene Zieldateien, Konfliktlogik, Synchronisation, Leser für
FTP-/WebDAV-/S3-Listen, AWS-Signatur gegen das Referenzbeispiel von AWS, MCP-Schnittstelle). Sie brauchen kein Netzwerk. Die 17
Integrationstests gegen echte Server werden dabei übersprungen.

### Integrationstests gegen echte lokale Server

Alle Testserver lauschen nur auf `127.0.0.1` und arbeiten in Wegwerf-Ordnern unter `.build/`.

```bash
Scripts/local-sftp-server.sh start     # sshd des eigenen Benutzers auf Port 2222, Wegwerf-Schlüssel
Scripts/test-servers.sh start          # FTP 2121, FTPS 2122, WebDAV 8081/8082, S3 5005 (Python, wird beim ersten Mal eingerichtet)
```

```bash
D="$PWD/.build/sftp-test"
DODO_PROTOCOL_TESTS=1 DODO_SFTP_TESTS=1 DODO_SFTP_USER=$USER DODO_SFTP_KEY="$D/client" \
  DODO_SFTP_KEYS_DIR="$D" DODO_SFTP_DIR="$D/root" swift test
```

```bash
Scripts/test-servers.sh stop
Scripts/local-sftp-server.sh stop
```

`testManyListingsDoNotExhaustTheSession` listet einen Ordner 2300-mal über eine Verbindung auf (1500-mal nacheinander,
800-mal gleichzeitig). Aussagekräftig ist er nur, wenn der Testserver wenige offene Handles erlaubt – dann scheiterte
die ungepatchte SFTP-Bibliothek bei der 98. Auflistung mit „abgelehnt (Failure)“:

```bash
(ulimit -n 100; Scripts/local-sftp-server.sh start)
```

Jedes Protokoll durchläuft denselben Prüfablauf (`ProtocolIntegrationTests.conformance`): Ordner anlegen, hochladen,
auflisten, umbenennen (Name mit Leerzeichen, Umlaut, Sonderzeichen), 1,3 MB hin und zurück mit bitgenauem Vergleich,
Download fortsetzen, Upload über die Warteschlange mit Pause, Fehlermeldung für Fehlendes, Synchronisation (zweiter
Lauf findet nichts), vorhandene Datei über die Warteschlange ersetzen mit Prüfsummen-Kontrolle (keine Teil-Datei bleibt
liegen), die Befehle der MCP-Schnittstelle (`McpFlow.swift`), rekursiv löschen. Dazu: falsches Passwort, nicht erreichbarer Server, FTPS lehnt unbekannte
Zertifikate und Klartext ab, Host-Key-Prüfung, Schlüsselvarianten, System-SSH mit Ed25519, RSA und Passphrase-Abfrage.

Die Docker-Variante (`docker compose up -d`, `atmoz/sftp`) ist vorbereitet, aber **nie gelaufen** – Docker Desktop
startete auf dem Entwicklungsrechner nicht.

### Von Hand ausprobieren

1. Testserver starten (Variante A) und App öffnen.
2. **⌘B** – neues Bookmark: Adresse `127.0.0.1`, Port `2222`, eigener Benutzername, Methode „SSH-Schlüssel“,
   Schlüsseldatei `.build/sftp-test/client`, Startordner auf dem Server `.build/sftp-test/root` (voller Pfad).
3. „Sichern und verbinden“ – beim ersten Mal erscheint die Abfrage „Unbekannter Server“ mit Fingerabdruck.
4. Dateien zwischen den Hälften ziehen, in der Warteschlange pausieren/fortsetzen, **⇧⌘S** für die Synchronisation.
5. Resume nach Absturz: großen Download starten, App hart beenden (`pkill -9 ftp-dodo`), neu starten – der Transfer
   steht auf „Pausiert“ und setzt nach „Fortsetzen“ an der Abbruchstelle an.

## Tastaturkürzel

| Aktion | Kürzel | | Aktion | Kürzel |
|---|---|---|---|---|
| Schnell verbinden | ⌘K | | Hochladen | ⌘U |
| Neues Bookmark | ⌘B | | Herunterladen | ⌘D |
| Verbindung trennen | ⌘E | | Synchronisieren | ⇧⌘S |
| Neuer Ordner | ⇧⌘N | | Alle pausieren / fortsetzen | ⇧⌘P / ⌥⌘P |
| Umbenennen | ↩ in der Liste, ⇧⌘R | | SSH-Terminal | ⇧⌘T |
| Löschen | ⌘⌫ | | Liste filtern / Unterordner durchsuchen | ⌘F / ⌥⌘F |
| Duplizieren | ⇧⌘D | | Aktualisieren | ⌘R |
| Berechtigungen | ⌘I | | Lokale Seite ein/aus | ⇧⌘L |
| Vorschau | Leertaste, ⌘Y | | Fokus-Modus | ⇧⌘F |
| Im Editor bearbeiten | ⇧⌘O | | Warteschlange/Protokoll ein/aus | ⌘J |
| Als Laufwerk einbinden | ⇧⌘M | | | |
| Öffnen / Ordner hoch | ⌘↓ / ⌘↑ | | Versteckte Dateien | ⇧⌘. |
| Hilfe | ⌘? | | | |

## Kommandozeile `dodo`

Für Skripte und Automatisierung. Nutzt dieselben Bookmarks und denselben Schlüsselbund wie die App.

Die App enthält `dodo` unter `Contents/Helpers/dodo`. Aus dem Quellstand geht auch:

```bash
swift build -c release && cp .build/release/dodo /usr/local/bin/
```

```
dodo bookmarks
dodo ls   <bookmark>[:pfad]
dodo get  <bookmark>:<datei-oder-ordner> [ziel]
dodo put  <datei-oder-ordner>… <bookmark>:<ordner>
dodo rm   <bookmark>:<pfad>
dodo sync <bookmark> <lokaler-ordner> <server-ordner> [--mode upload|download|both] [--delete] [--yes]
```

`dodo get` und `dodo put` ersetzen vorhandene Dateien ohne Rückfrage. Mit `--skip-existing` bleiben vorhandene Dateien
unberührt, mit `--newer-only` wird nur ersetzt, wenn die Quelle neuer ist (ohne bekanntes Datum wird nicht ersetzt).

`dodo sync` zeigt ohne `--yes` nur die Vorschau. Unbekannte SSH-Server werden ohne Terminal abgelehnt; für Skripte
gibt es `--accept-new-host-key` (geänderte Schlüssel bleiben abgelehnt). Konflikte überspringt die Kommandozeile.
Aus Kurzbefehlen und anderen Programmen lässt sich außerdem `ftp-dodo://connect?bookmark=<Name>` öffnen.

## MCP-Schnittstelle (KI-Zugriff)

`dodo mcp` ist ein MCP-Server über stdio. Das KI-Programm startet ihn selbst, es gibt keinen Netzwerk-Port. Er liegt
in der App unter `Contents/Helpers/dodo`.

1. In der App: Einstellungen ▸ **KI-Zugriff** einschalten und je Bookmark freigeben („Nur lesen“ oder „Lesen und
   schreiben“, Ordner auf dem Server, lokale Ordner). Ohne das lehnt der Server jeden Zugriff ab.
2. Im KI-Programm eintragen (die App zeigt den Text mit dem richtigen Pfad zum Kopieren), für Claude Code:

```bash
claude mcp add --scope user ftp-dodo -- /Applications/ftp-dodo.app/Contents/Helpers/dodo mcp
```

Für Claude Desktop in der Konfigurationsdatei:

```json
{ "mcpServers": { "ftp-dodo": { "command": "/Applications/ftp-dodo.app/Contents/Helpers/dodo", "args": ["mcp"] } } }
```

| Befehl | braucht | Zweck |
|---|---|---|
| `list_bookmarks` | – | freigegebene Server, ohne Adresse und Zugangsdaten |
| `list_directory`, `stat`, `search` | Lesen | Ordner auflisten (in Seiten), Eintrag ansehen, Namen suchen |
| `read_file` | Lesen | Textdatei bis 1 MB, mit sha256 |
| `compare` | Lesen | Abgleich-Vorschau lokal ↔ Server mit `plan_id`, 10 Minuten gültig |
| `verify` | Lesen | lokale und entfernte Datei per Prüfsumme vergleichen |
| `download` | Lesen | in freigegebene lokale Ordner; ersetzt nur mit `overwrite` **und** Schreibfreigabe |
| `upload` | Schreiben | mit Kontrolle wie in der App; ersetzt nur mit `overwrite` |
| `write_file` | Schreiben | Textdatei; Vorhandenes nur mit `expected_sha256` aus `read_file` |
| `create_directory`, `rename` | Schreiben | anlegen; umbenennen und verschieben, nie über Vorhandenes |
| `sync_apply` | Schreiben | genau die Vorschau aus `compare`, ohne Konflikte, ohne Löschen; ersetzt ältere Dateien der Zielseite |

Es gibt kein Löschen, kein Lesen oder Setzen von Passwörtern, kein Ändern von Bookmarks, kein Vertrauen in neue
Server-Schlüssel, keine Befehle auf dem Server. Verknüpfungen werden nicht verfolgt, versteckte Dateien nur nach
eigener Freigabe. Je Aufruf höchstens 500 Dateien und 1 GB. Jeder Aufruf steht im Protokoll (ohne Dateiinhalte).
Dateinamen und gelesene Inhalte gehen an den Anbieter der KI.

## Versteckte Dateien in Ordnern

Beim Hoch- und Herunterladen von **Ordnern** entscheidet das Bookmark („Versteckte Dateien in Ordnern“):

- **Nachfragen** (Standard): Enthält die Auswahl Einträge, deren Name mit einem Punkt beginnt, und werden versteckte
  Dateien gerade nicht angezeigt (⇧⌘.), nennt ein Dialog sie: Auslassen (Vorgabe), Mitkopieren oder Abbrechen, auf
  Wunsch für das Bookmark gemerkt. Sind sie eingeblendet, kommen sie mit.
- **Mitkopieren** oder **Auslassen**: ohne Dialog.

Selbst ausgewählte Dateien und Ordner werden immer übertragen, auch versteckte. `.DS_Store` aus dem Inneren eines
Ordners wird nie übertragen. Bei „Auslassen“ lässt auch die Synchronisation sie zunächst weg (Schalter im Dialog,
überwachte Abgleiche). Die Kommandozeile fragt nie: ohne „Auslassen“ im Bookmark kommt Verstecktes mit;
`--skip-hidden` und `--include-hidden` gehen vor.

## Datei am Ziel schon vorhanden

Bevor etwas in die Warteschlange kommt, prüft die App, welche Zieldateien es schon gibt (Bookmark → „Datei am Ziel
schon vorhanden“):

- **Nachfragen** (Standard): Ein Dialog listet die betroffenen Dateien mit Größe und Datum beider Seiten. Je Datei oder
  für alle: Ersetzen, Überspringen, Beide behalten (neuer Name „bild 2.jpg“), dazu „Nur neuere ersetzen“. Vorbelegt ist
  „Überspringen“. Identische Dateien (gleiche Größe, Datum auf zwei Sekunden gleich) werden ohne Rückfrage übersprungen.
- **Immer ersetzen**, **Immer überspringen**, **Nur ersetzen, wenn die Quelle neuer ist**: ohne Dialog.

Die Prüfung fragt den Server nicht je Datei, sondern listet jeden betroffenen Ordner einmal auf (bis zu vier zugleich);
Ordner, die es am Ziel noch nicht gibt, werden nicht abgefragt. Bei „Immer ersetzen“ entfällt sie ganz. Solange die App
Ordner liest, prüft oder anlegt, zeigt sie das mitten im Fenster an, mit „Abbrechen“. Bleibt nach der Prüfung nichts zu
übertragen, meldet die App „Nichts zu übertragen“ und legt auch keine Ordner an; sonst legt sie nur Ordner an, in die
eine Datei übertragen wird, und leere Ordner aus der Auswahl.

Das gilt für Hochladen und Herunterladen aus der App (Menü, Symbolleiste, Ziehen und Ablegen). Die Synchronisation hat
ihre eigene Vorschau; das Zurückladen einer im Editor bearbeiteten Datei ersetzt ohne Rückfrage.

## Datensicherheit bei Übertragungen

Grundsatz: lieber eine Fehlermeldung als eine still beschädigte Datei.

- **Immer:** Nach jeder Übertragung wird die Größe verglichen und geprüft, ob sich die Quelle währenddessen geändert
  hat (Größe und Änderungsdatum vor und nach dem Transfer). Stimmt etwas nicht, wird die Kopie verworfen und der
  Transfer steht auf „Fehlgeschlagen“; „Erneut versuchen“ beginnt von vorn.
- **Downloads** landen in `<Name>.dodopart` und bekommen den echten Namen erst nach bestandener Prüfung.
- **Uploads** landen auf dem Server unter `<Name>.<Kennung>.dodopart` und ersetzen das Ziel erst nach bestandener
  Prüfung. Eine vorhandene Datei bleibt bis dahin unberührt, ihre Berechtigungen werden übernommen. Ausnahme S3: Dort
  erscheint ein Objekt ohnehin erst, wenn es vollständig ist. Nach einem Abbruch (nicht nach einer Pause) wird die
  Teil-Datei auf dem Server entfernt.
- **Fortsetzen** nur, wenn Größe und Änderungsdatum der Quelle noch dieselben sind wie beim Start. Sonst beginnt der
  Transfer von vorn – ein Gemisch aus altem Anfang und neuem Rest entsteht nicht.
- **Prüfsumme** (Bookmark → „Kontrolle nach der Übertragung“):

| Einstellung | SFTP | S3 / B2 | FTP, FTPS, WebDAV, Nextcloud |
|---|---|---|---|
| Nur Größe vergleichen | – | – | – |
| Prüfsumme, wenn der Server sie liefert (Standard) | SHA-256 über `sha256sum`/`shasum` auf dem Server; bei Konten ohne Befehlsausführung nur Größe | MD5 aus dem ETag | nur Größe |
| Immer Prüfsumme | wie oben, sonst Zurücklesen | wie oben, sonst Zurücklesen | Datei wird nach der Übertragung noch einmal gelesen und mit SHA-256 verglichen (etwa doppelte Zeit) |

Grenzen:
- Mit der Standardeinstellung bleibt bei FTP, FTPS und WebDAV ein Fehler unentdeckt, der die Größe nicht ändert. Bei
  FTPS und WebDAV über https schützt die Verschlüsselung den Transportweg; bei unverschlüsseltem FTP nicht. Wer dort
  sicher gehen will, wählt „Immer Prüfsumme“.
- Bei S3 gibt es keine MD5-Prüfsumme für mehrteilig hochgeladene Objekte und bei Verschlüsselung mit KMS oder eigenem
  Schlüssel; dann gilt die Zeile „sonst Zurücklesen“ bzw. nur die Größe.
- Die Prüfsumme erkennt Fehler bei Übertragung und Ablage. Sie schützt nicht vor einer Platte, die später Daten verliert.
- Ersetzt SFTP oder WebDAV eine vorhandene Datei (beide benennen nicht auf vorhandene Namen um), geht die alte erst
  unter `<Name>.<Kennung>.bak.dodopart`, dann die neue an ihren Platz, zuletzt wird die alte gelöscht. Bricht die
  Verbindung dazwischen ab, liegen beide Fassungen auf dem Server. Bis Build 65 wurde die alte zuerst gelöscht.
- Auf dem Mac ersetzt `rename(2)` die alte Datei in einem Schritt. Ein Ordner wird nie durch eine Datei ersetzt.
- Vorschau, Remote-Bearbeiten (Herunterladen zum Öffnen) und „Duplizieren“ laufen nicht über die Warteschlange und
  werden nicht per Prüfsumme kontrolliert. Das Zurückladen einer bearbeiteten Datei läuft über die Warteschlange.

## Geschwindigkeit bei vielen kleinen Dateien

Bei kleinen Dateien bestimmt nicht die Bandbreite die Dauer, sondern die Zahl der Anfragen an den Server mal dessen
Antwortzeit. Die Absicherung seit 0.3 (vorläufiger Name, Größenvergleich, Prüfsumme, Umbenennen) kostet je Datei einige
Anfragen. Dagegen hilft:

- **Gleichzeitige Übertragungen** im Bookmark erhöhen (1–8; neue Bookmarks beginnen mit 4, ältere stehen auf 2).
- Die Warteschlange listet jeden Zielordner nur einmal auf, statt je Datei zu fragen, und merkt sich, ob der Server
  beim Ersetzen erst löschen muss.
- „Nur Größe vergleichen“ spart die Prüfsummen-Anfrage je Datei.

Gemessen gegen den lokalen SFTP-Testserver mit künstlich 40 ms Antwortzeit, 60 Dateien zu 3 KB ersetzen, mit
Prüfsumme: 19,3 s vor der Änderung, 15,2 s danach (2 gleichzeitig), 8,2 s mit 4, 4,9 s mit 8 gleichzeitigen Übertragungen.

## Datensicherheit: Prüfung Dezember 2026

Alle Stellen, die Dateien oder gespeicherte Daten verändern, mit Befund, Status und Test:
[Docs/Reports/2026-12-Datensicherheit.md](Docs/Reports/2026-12-Datensicherheit.md). Die korrigierte SSH-Bibliothek hat
einen eigenen Test: `swift test --package-path Vendor/swift-nio-ssh`.

## Release-Akten

Je veröffentlichter Version eine Akte unter `Docs/Releases/v<Version>.md` (Änderungen, Abhängigkeiten, Tests,
Datenformat, bekannte Fehler, Verlauf); Regel in `CLAUDE.md`.

## Funktionsstand

„Automatisch getestet“ heißt: durch die Tests oben. „In der App geprüft“ heißt: in der laufenden App ausprobiert.

| Bereich | Stand |
|---|---|
| SFTP eingebaut: Passwort, Ed25519-Schlüssel (auch mit Passphrase), eigene Host-Key-Prüfung | automatisch getestet, in der App geprüft |
| SFTP über System-SSH: SSH-Agent, RSA, `~/.ssh/config`, Rückfragen als App-Dialog | automatisch getestet (Ed25519, RSA, Passphrase, unbekannter Server), in der App geprüft |
| 2FA / Einmalcodes, Sicherheitsschlüssel (Passkeys) über System-SSH | gebaut; **nicht geprüft**, weil kein Testserver mit 2FA verfügbar war |
| Agent Forwarding (`ssh -A`) im Terminal | gebaut, **nicht geprüft** |
| FTP und FTPS (TLS erzwungen, Zertifikat geprüft) | automatisch getestet (auch Umlaute Byte für Byte); FTP in der App geprüft |
| WebDAV, Nextcloud | WebDAV automatisch getestet und in der App geprüft; Nextcloud nur über denselben Code, **nicht an einer echten Nextcloud geprüft** |
| Amazon S3, Backblaze B2 (S3-Schnittstelle) | gegen lokalen S3-Testserver automatisch getestet, Signatur gegen AWS-Referenz; **nicht an echtem AWS/B2 geprüft** |
| Google Drive, OneDrive, Dropbox | **fehlt** – braucht je eine beim Anbieter registrierte App (OAuth-Client-ID) |
| Bookmarks, Verlauf, ⌘K, mehrere Fenster/Tabs, Einzel-Fenster-Modus | in der App geprüft |
| Dateioperationen (umbenennen, löschen, duplizieren, neuer Ordner, Rechte) | automatisch getestet; Ordner duplizieren auf dem Server fehlt |
| Drag & Drop lokal ↔ Server, Finder → Server | Mac → Server von Stephan am 19.11.2026 von Hand an einem echten Server bestätigt; Server → Mac und aus dem Finder **von Hand nicht geprüft**; ein automatischer Ziehversuch war zuvor ohne Wirkung geblieben |
| Warteschlange: Prioritäten, Pause, Fortsetzen, Limit pro Server, Resume nach Absturz | automatisch getestet, in der App geprüft |
| Resume je Protokoll | Download überall; Upload bei SFTP und FTP. WebDAV und S3 beginnen einen unterbrochenen Upload neu |
| Versteckte Dateien in Ordnern (Regel pro Bookmark, Dialog, `--skip-hidden`/`--include-hidden`) | automatisch getestet; in einer Testkopie beim Hochladen gegen lokales SFTP geprüft (Dialog, „Auslassen“, „merken“), Kommandozeile beim Hochladen geprüft. Dialog beim Herunterladen, „Mitkopieren“ im Dialog, die Auswahl im Bookmark und die Vorgabe in der Synchronisation **nicht von Hand geprüft**; veröffentlicht mit Build 65 |
| Rückfrage bei vorhandener Zieldatei (Dialog, Regel pro Bookmark, `--skip-existing`, `--newer-only`) | automatisch getestet; Dialog beim Hochladen in der App geprüft (Ersetzen, Beide behalten, identische Datei), Kommandozeile gegen SFTP geprüft; Rückfrage von Stephan am 19.11.2026 an einem echten Server bestätigt; ob dabei auch Herunterladen und die festen Regeln im Bookmark geprüft wurden, ist **nicht festgehalten** |
| Datensicherheit: Größenvergleich, Fortsetzen nur bei unveränderter Quelle, Upload unter vorläufigem Namen, Prüfsumme | automatisch getestet (auch mit absichtlich verfälschten Bytes) und über die Kommandozeile gegen SFTP geprüft; Einstellung im Bookmark in der App **nicht von Hand geprüft**. Siehe „Datensicherheit bei Übertragungen“ |
| Synchronisation mit Vorschau und Konfliktlösung | automatisch getestet, in der App geprüft |
| Überwachter Abgleich (regelmäßig vergleichen, Hinweis im Fenster, Bestätigung in der Vorschau) | gebaut, Datenhaltung getestet; Ablauf in der App **nicht geprüft**. Läuft nur bei bestehender Verbindung |
| Remote bearbeiten mit automatischem Upload | in der App geprüft (Standard-Editor); VS Code **nicht geprüft** |
| Suche in Unterordnern (⌥⌘F), Filter mit Wildcards (⌘F) | lokal in der App geprüft; auf dem Server über denselben Code |
| ZIP: Inhalt ansehen (lokal und vom Server), lokal packen/entpacken | Ansehen in der App geprüft; Packen/Entpacken **nicht geprüft**. ZIP auf dem Server erstellen fehlt |
| Vorschau (Quick Look), SSH-Terminal | gebaut, **nicht geprüft** |
| Als Laufwerk einbinden (⇧⌘M) | WebDAV und FTP (nur lesend) über macOS; SFTP nur mit installiertem macFUSE/sshfs. **Nicht geprüft.** Kein eigener Finder-Dienst (File Provider) |
| Kommandozeile `dodo`, Adresse `ftp-dodo://connect` | Kommandozeile gegen SFTP geprüft; Adresse **nicht geprüft** |
| MCP-Schnittstelle (`dodo mcp`, Einstellungen ▸ KI-Zugriff) | automatisch getestet (Freigaben, Pfadschutz, Befehle) und im gemeinsamen Prüfablauf gegen die lokalen Testserver; der gebaute Helfer gegen lokales SFTP geprüft; Claude Code 2.1.292 verbindet sich (`claude mcp list`). Einstellungsbereich am 02.12.2026 in einer Testkopie angesehen (Deutsch; Schalter, Freigabe, Ordner, Einrichtungstexte, leeres Protokoll); Auswahl der Zugriffsart und Ordner-Dialog nicht bedient. Aufrufe durch eine KI, Claude Desktop und die Schlüsselbund-Abfrage des Helfers **nicht geprüft** |
| Schlüsselbund, Schutz vor Bildschirmaufnahme, lokale Datenhaltung, Protokoll mit Export | in der App geprüft |
| „Über ftp-dodo“ mit Hinweis „Kostenlose Software“ und Verweis auf die Nutzungsbedingungen; Fenster „Lizenzen“ (Hilfe ▸ Lizenzen) mit den Lizenztexten der enthaltenen Pakete | in der beglaubigten App (Build 53) angesehen: Über-Fenster und Fenster „Lizenzen“ auf Deutsch, erster Eintrag; englische Fassung und die übrigen Einträge **nicht angesehen**; alle elf Dateien liegen in `Contents/Resources` |
| Hilfe (Menü „Hilfe“, ⌘?), App-Icon, Copyright; Fenstergröße und -position, Teiler zwischen den Bereichen und Spaltenbreiten merken | in der App geprüft (Schließen und Wiederöffnen, Neustart, zweites Fenster; Teiler nach Neustart); Spaltenbreiten **nicht geprüft** |
| AppleScript, Kurzbefehle-Aktionen | **fehlt** |

Bekannte Einschränkungen: RSA-Schlüssel funktionieren nur über „System-SSH“. S3 kann Ordner nicht umbenennen und
lädt Dateien in einem Stück hoch (bis 5 GB). Unverschlüsseltes http lässt macOS nur zu Adressen im lokalen Netz zu.

Remote `origin` = https://github.com/svradecke/ftp-dodo, privat, angelegt 17.11.2026; gepusht: `main` und die Tags `v0.4`, `v1.0`, `v1.1`.

Die Build-Nummer wird nicht von Hand gepflegt: `Scripts/set-build-number.sh` zählt sie bei jedem Build um eins
hoch. Der Zähler steht in `.build-number` (nicht im Repository, gilt also je Rechner); fehlt die Datei, beginnt er bei
der Zahl der Git-Commits. Die Version steht in `project.yml`.

Das App-Icon wird gezeichnet, nicht von Hand gepflegt: `swiftc -O -parse-as-library Scripts/DodoMarke.swift Scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon`
schreibt alle Größen nach `App/Resources/Assets.xcassets`. Der Dodo selbst steht in `Scripts/DodoMarke.swift`
(gemeinsame Vorlage aller Dodo-Apps, Repo `dodo-marke`, nie hier ändern); `make-icon.swift` hat nur Farbe und Pfeile. Die Hilfetexte stehen in `App/Sources/HelpView.swift`.

Architektur und Designentscheidungen: [Docs/ARCHITEKTUR.md](Docs/ARCHITEKTUR.md). Bestandsaufnahme für die App-Sandbox
(Mac App Store): [Docs/SANDBOX.md](Docs/SANDBOX.md). Planung: [ROADMAP.md](ROADMAP.md).
